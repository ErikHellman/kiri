import Foundation

/// Format ▸ Bold and Italic in a Markdown text: which marks go in and which
/// go away. A key looks only at the paragraphs of its selection, and reads
/// their marks as the preview does (`MarkdownMarks`).
extension MarkdownEditing {
    public enum Emphasis: Sendable {
        case bold, italic

        var marks: String { self == .bold ? "**" : "*" }
        /// A run of this many marks has it: 1 is italic, 2 bold, 3 both.
        func isIn(run count: Int) -> Bool { self == .bold ? count >= 2 : count % 2 == 1 }
    }

    /// What a key does for one caret or selection.
    struct Emphasized {
        /// Down the text.
        var edits: [TextEdit]
        /// The text that stays selected, or the caret, before the edits.
        var selection: Range<Int>
        /// What goes in at the ends of the selection goes in outside it. A
        /// caret has it outside at one of its sides only.
        var lowerStays = false
        var upperStays = true
        /// The caret is so far into the pair of marks that goes in at it.
        var inPair = 0

        func after(_ all: TextEdits) -> Range<Int> {
            let lower = all.moved(selection.lowerBound, stays: lowerStays) + inPair
            return lower..<max(lower, all.moved(selection.upperBound, stays: upperStays) + inPair)
        }
    }

    /// `emphasis` on or off for `selection`: for the word of a caret, or for
    /// the text of each line of a selection. Nil where nothing changes.
    func emphasized(_ emphasis: Emphasis, _ selection: Range<Int>, _ paragraphs: Paragraphs) -> Emphasized? {
        if selection.isEmpty { return emphasized(emphasis, caret: selection.lowerBound, paragraphs) }
        var parts: [(text: Range<Int>, inline: MarkdownMarks)] = []
        let first = lines.line(at: selection.lowerBound), last = lines.line(at: selection.upperBound)
        for line in first...last {
            for piece in pieces(ofLine: line) {
                let part = trimmed(piece.clamped(to: selection))
                guard !part.isEmpty, !isCode(line: line), let inline = paragraphs.inline(ofLine: line),
                      let core = inline.core(of: part) else { continue }
                parts.append((core, inline))
            }
        }
        guard let start = parts.first?.text.lowerBound, let end = parts.last?.text.upperBound,
              let edits = toggling(emphasis, parts) else { return nil }
        // (A backslash at the end stays outside the marks.)
        return Emphasized(edits: edits, selection: start..<(isEscaped(end, from: start) ? end - 1 : end))
    }

    private func emphasized(_ emphasis: Emphasis, caret: Int, _ paragraphs: Paragraphs) -> Emphasized? {
        let line = lines.line(at: caret)
        guard let content = content(ofLine: line), caret >= content.range.lowerBound, !isCode(line: line) else { return nil }
        let inline = paragraphs.inline(ofLine: line)
        if inline?.opaque.contains(where: { $0.lowerBound < caret && caret < $0.upperBound }) == true { return nil }

        if let inline {
            let word = inline.link(at: caret) ?? word(at: caret, in: content.range) ?? inline.textOfMarks(around: caret)
            if let word {
                guard let core = inline.core(of: word), let edits = toggling(emphasis, [(core, inline)]) else { return nil }
                return Emphasized(edits: edits, selection: caret..<caret, lowerStays: caret >= core.upperBound)
            }
        }
        // In no word: a pair of marks with the caret between them. Another
        // press takes the pair away again.
        guard !isEscaped(caret, from: content.range.lowerBound) else { return nil }
        let pair = pair(around: caret, in: content.range, inline)
        if emphasis.isIn(run: pair) {
            let count = emphasis.marks.utf16.count
            return Emphasized(edits: [TextEdit((caret - count)..<(caret + count), "")], selection: caret..<caret)
        }
        guard content.kind != .rule || pair > 0 else { return nil }
        return Emphasized(edits: [TextEdit(caret..<caret, emphasis.marks + emphasis.marks)], selection: caret..<caret,
                          lowerStays: true, inPair: emphasis.marks.utf16.count)
    }

    /// The edits for the parts of one selection: the marks away if all of
    /// them have some, otherwise marks around those that have none.
    private func toggling(_ emphasis: Emphasis, _ parts: [(text: Range<Int>, inline: MarkdownMarks)]) -> [TextEdit]? {
        let there = parts.map { $0.inline.marks(of: emphasis, around: $0.text) }
        if !parts.isEmpty, there.allSatisfy({ !$0.isEmpty }) {
            return Set(there.joined()).sorted { $0.lowerBound < $1.lowerBound }.map { TextEdit($0, "") }
        }
        // Marks can't cross other marks: they go around all of those.
        var wraps: [(range: Range<Int>, inline: MarkdownMarks)] = []
        for (part, marks) in zip(parts, there) where marks.isEmpty {
            let range = part.inline.widened(part.text)
            if let before = wraps.last, before.range.upperBound > range.lowerBound {
                wraps[wraps.count - 1].range = before.range.lowerBound..<max(before.range.upperBound, range.upperBound)
            } else {
                wraps.append((range, part.inline))
            }
        }
        var edits: [TextEdit] = []
        for wrap in wraps {
            var (lower, upper) = (wrap.range.lowerBound, wrap.range.upperBound)
            // A backslash would take the meaning of the mark after it away.
            if isEscaped(lower, from: 0) { lower -= 1 }
            if isEscaped(upper, from: lower) { upper -= 1 }
            guard lower < upper else { continue }
            edits.append(TextEdit(lower..<lower, emphasis.marks))
            edits += wrap.inline.marks(of: emphasis, inside: wrap.range).map { TextEdit($0, "") }
            edits.append(TextEdit(upper..<upper, emphasis.marks))
        }
        return edits.isEmpty ? nil : edits
    }

    // MARK: The text of a line

    enum LineKind {
        /// A line of a paragraph, also in an item or a quote.
        case text
        /// A heading or a row of a table: a paragraph by itself.
        case alone
        /// No text: an empty line, a line across the page or under a
        /// heading, the wall under a table's header, the fence of code.
        case rule
    }

    /// Where the text of a line is, after its quotes, list marker and "#".
    func content(ofLine line: Int) -> (range: Range<Int>, kind: LineKind)? {
        let range = lines.range(ofLine: line), markup = markup(ofLine: line)
        var lower = range.lowerBound + markup.textStart
        guard lower <= range.upperBound else { return nil }
        guard !markup.isBlank, lower < range.upperBound else { return (lower..<range.upperBound, .text) }
        let first = text.character(at: lower)
        switch first {
        case 0x23: // #
            var at = lower
            while at < range.upperBound, text.character(at: at) == 0x23 { at += 1 }
            guard at - lower <= 6, at == range.upperBound || Self.isBlank(text.character(at: at)) else { break }
            while at < range.upperBound, Self.isBlank(text.character(at: at)) { at += 1 }
            lower = at
            // The "#" it can end with are no text.
            var end = trimmed(lower..<range.upperBound).upperBound
            while end > lower, text.character(at: end - 1) == 0x23 { end -= 1 }
            let closes = end == lower || Self.isBlank(text.character(at: end - 1))
            return (lower..<(closes ? end : range.upperBound), .alone)
        case 0x60, 0x7E: // ``` and ~~~
            var at = lower
            while at < range.upperBound, text.character(at: at) == first { at += 1 }
            let rest = NSRange(at..<range.upperBound)
            if at - lower >= 3, first == 0x7E || text.range(of: "`", range: rest).location == NSNotFound { return (lower..<range.upperBound, .rule) }
        case 0x2A, 0x2D, 0x3D, 0x5F: // * - = _
            var count = 0, at = lower
            while at < range.upperBound, text.character(at: at) == first || Self.isBlank(text.character(at: at)) {
                if text.character(at: at) == first { count += 1 }
                at += 1
            }
            if at == range.upperBound, count > 2 || first == 0x2D || first == 0x3D { return (lower..<range.upperBound, .rule) }
        case 0x7C: // |
            let isWall = (lower..<range.upperBound).allSatisfy { [0x7C, 0x2D, 0x3A, 0x20, 0x09].contains(text.character(at: $0)) }
            return (lower..<range.upperBound, isWall ? .rule : .alone)
        default: break
        }
        return (lower..<range.upperBound, .text)
    }

    /// The text of a line that gets marks of its own: all of it, or each
    /// cell of a table's row.
    private func pieces(ofLine line: Int) -> [Range<Int>] {
        guard let content = content(ofLine: line), content.kind != .rule else { return [] }
        let range = content.range
        guard !range.isEmpty, text.character(at: range.lowerBound) == 0x7C else { return [range] }
        var cells: [Range<Int>] = [], start = range.lowerBound, at = start
        while at < range.upperBound {
            let unit = text.character(at: at)
            if unit == 0x7C {
                cells.append(start..<at)
                start = at + 1
            }
            at += unit == 0x5C ? 2 : 1
        }
        cells.append(start..<range.upperBound)
        return cells
    }

    private func trimmed(_ range: Range<Int>) -> Range<Int> {
        var (lower, upper) = (range.lowerBound, range.upperBound)
        while lower < upper, Self.isBlank(text.character(at: lower)) { lower += 1 }
        while upper > lower, Self.isBlank(text.character(at: upper - 1)) { upper -= 1 }
        return lower..<upper
    }

    /// A backslash before `offset` takes the meaning of what is there away.
    private func isEscaped(_ offset: Int, from start: Int) -> Bool {
        var at = offset
        while at > start, text.character(at: at - 1) == 0x5C { at -= 1 }
        return (offset - at) % 2 == 1
    }

    /// The word a caret is in or at the end of: letters and digits, with
    /// the "'" and "_" between them, and the "." in a number.
    private func word(at caret: Int, in line: Range<Int>) -> Range<Int>? {
        func scalar(_ at: Int) -> Unicode.Scalar? { line.contains(at) ? text.scalar(at: at) : nil }
        func scalar(before at: Int) -> Unicode.Scalar? { at > line.lowerBound ? text.scalar(before: at) : nil }
        func isJoined(_ joint: Unicode.Scalar, _ left: Unicode.Scalar?, _ right: Unicode.Scalar?) -> Bool {
            guard let left, let right else { return false }
            switch joint {
            case "'", "’", "_": return left.isInWord && right.isInWord
            case ".", ",": return left.properties.numericType != nil && right.properties.numericType != nil
            default: return false
            }
        }
        var lower = caret, upper = caret
        while let next = scalar(before: lower) {
            let width = next.utf16.count
            guard next.isInWord || isJoined(next, scalar(before: lower - width), scalar(lower)) else { break }
            lower -= width
        }
        while let next = scalar(upper) {
            let width = next.utf16.count
            guard next.isInWord || isJoined(next, scalar(before: upper), scalar(upper + width)) else { break }
            upper += width
        }
        guard lower < upper else { return nil }
        #if canImport(Darwin)
        // Chinese, Japanese and Thai have no spaces between words: macOS
        // knows where they are.
        if (lower..<upper).contains(where: { (0x0E00..<0x0F00).contains(text.character(at: $0)) || text.character(at: $0) >= 0x2E80 }) {
            var found: Range<Int>?
            text.enumerateSubstrings(in: NSRange(lower..<upper), options: [.byWords, .substringNotRequired]) { _, range, _, stop in
                guard range.location <= caret, caret <= NSMaxRange(range) else { return }
                found = range.location..<NSMaxRange(range)
                // (Between two words it is in the second.)
                if caret < NSMaxRange(range) { stop.pointee = true }
            }
            if let found { return found }
        }
        #endif
        return lower..<upper
    }

    /// How many "*" (or "_") are on both sides of a caret, and are not the
    /// marks of some text.
    private func pair(around caret: Int, in line: Range<Int>, _ inline: MarkdownMarks?) -> Int {
        guard caret > line.lowerBound, caret < line.upperBound else { return 0 }
        let mark = text.character(at: caret)
        guard mark == 0x2A || mark == 0x5F, text.character(at: caret - 1) == mark else { return 0 }
        func isFree(_ at: Int) -> Bool {
            line.contains(at) && text.character(at: at) == mark && inline?.spans.contains { $0.open.contains(at) || $0.close.contains(at) } != true
        }
        var count = 0
        while isFree(caret + count), isFree(caret - count - 1) { count += 1 }
        return count > 0 && isEscaped(caret - count, from: line.lowerBound) ? count - 1 : count
    }

    // MARK: Paragraphs

    /// The paragraphs that one key has read, so that the lines of a long
    /// one, and carets in it, don't each read it again.
    final class Paragraphs {
        private let editing: MarkdownEditing
        private var last: (lines: ClosedRange<Int>, inline: MarkdownMarks)?

        init(_ editing: MarkdownEditing) { self.editing = editing }

        /// The marks, code and links of the paragraph that `line` is in.
        func inline(ofLine line: Int) -> MarkdownMarks? {
            if let last, last.lines.contains(line) { return last.inline }
            guard let content = editing.content(ofLine: line), content.kind != .rule else { return nil }
            var (first, end) = (line, line)
            while first > 0, line - first < MarkdownEditing.farthestItem, editing.goesOn(from: first - 1, to: first) { first -= 1 }
            while end + 1 < editing.lines.lineCount, end - line < MarkdownEditing.farthestItem, editing.goesOn(from: end, to: end + 1) { end += 1 }
            let inline = MarkdownMarks(editing.text, (first...end).compactMap { editing.content(ofLine: $0)?.range })
            last = (first...end, inline)
            return inline
        }
    }

    /// The paragraph on the line `above` has `line` too.
    private func goesOn(from above: Int, to line: Int) -> Bool {
        let upper = markup(ofLine: above), lower = markup(ofLine: line)
        guard !upper.isBlank, !lower.isBlank, !lower.isItem, upper.quotes == lower.quotes else { return false }
        return content(ofLine: above)?.kind == .text && content(ofLine: line)?.kind == .text
    }
}

extension MultiCaret {
    /// Format ▸ Bold or Italic at every caret, each by itself. The carets
    /// and the selected text stay. Nil when nothing changes.
    public func emphasizing(_ emphasis: MarkdownEditing.Emphasis, in editing: MarkdownEditing) -> Change? {
        let paragraphs = MarkdownEditing.Paragraphs(editing)
        var edits: [TextEdit] = [], before: [TextEdit] = []
        var found: [Int: MarkdownEditing.Emphasized] = [:]
        for caret in ordered {
            guard let one = editing.emphasized(emphasis, caret.range, paragraphs) else { continue }
            found[caret.id] = one
            // Carets in the same word, or the same bold text, are one.
            guard one.edits != before else { continue }
            before = one.edits
            edits += one.edits.drop { edit in edits.last.map { edit.range.lowerBound < $0.range.upperBound } ?? false }
        }
        return keeping(edits) { caret, all in
            found[caret.id]?.after(all) ?? all.moved(caret.range.lowerBound)..<all.moved(caret.range.upperBound)
        }
    }
}

/// The bold and italic text of one paragraph of Markdown, by the rules of
/// CommonMark, with the code, tags and addresses in it, where "*" is no mark.
struct MarkdownMarks {
    /// One pair of marks, and the text between them.
    struct Span {
        let open: Range<Int>
        let close: Range<Int>
        let emphasis: MarkdownEditing.Emphasis

        var all: Range<Int> { open.lowerBound..<close.upperBound }
        var text: Range<Int> { open.upperBound..<close.lowerBound }
    }

    private(set) var spans: [Span] = []
    /// Code, tags, and the addresses of links: they stay as they are.
    private(set) var opaque: [Range<Int>] = []
    /// `[[Note]]`: the text of the link is the name of the note.
    private(set) var links: [Range<Int>] = []
    /// The runs of "*" and "_" as they are in the text, less what `spans`
    /// has of them.
    private var runs: [Run] = []

    private struct Run {
        var range: Range<Int>
        let mark: unichar
        let count: Int
        let opens: Bool
        let closes: Bool
        var isOut = false
    }

    /// `lines` are where the text of each line of the paragraph is.
    init(_ text: NSString, _ lines: [Range<Int>]) {
        for n in lines.indices { read(text, lines, from: n) }
        match()
    }

    // MARK: Reading

    private mutating func read(_ text: NSString, _ lines: [Range<Int>], from n: Int) {
        let line = lines[n], end = lines[lines.count - 1].upperBound
        // (Code can go on over the end of a line.)
        var at = max(line.lowerBound, opaque.last?.upperBound ?? 0)
        while at < line.upperBound {
            let unit = text.character(at: at)
            switch unit {
            case 0x5C: // \
                at += 2
            case 0x60: // `
                let count = Self.length(of: unit, text, at, end)
                if let close = Self.code(count, text, at + count, end) { opaque.append(at..<close); at = close } else { at += count }
            case 0x3C: // <
                if let close = Self.tag(text, at, line.upperBound) { opaque.append(at..<close); at = close } else { at += 1 }
            case 0x5B where at + 1 < line.upperBound && text.character(at: at + 1) == 0x5B: // [[
                let close = text.range(of: "]]", range: NSRange(at..<line.upperBound))
                if close.location == NSNotFound { at += 2 } else { links.append(at..<NSMaxRange(close)); at = NSMaxRange(close) }
            case 0x5D where at + 1 < line.upperBound && text.character(at: at + 1) == 0x28: // ](
                if let close = Self.address(text, at + 1, line.upperBound) { opaque.append((at + 1)..<close); at = close } else { at += 1 }
            case 0x2A, 0x5F: // * _
                let count = Self.length(of: unit, text, at, line.upperBound)
                runs.append(Self.run(unit, at..<(at + count), text, line))
                at += count
            default: at += 1
            }
        }
    }

    private static func length(of unit: unichar, _ text: NSString, _ start: Int, _ end: Int) -> Int {
        var at = start
        while at < end, text.character(at: at) == unit { at += 1 }
        return at - start
    }

    /// The end of the code that `count` backticks before `start` open.
    private static func code(_ count: Int, _ text: NSString, _ start: Int, _ end: Int) -> Int? {
        var at = start
        while at < end {
            let next = text.range(of: "`", options: .literal, range: NSRange(at..<end))
            guard next.location != NSNotFound else { return nil }
            let length = length(of: 0x60, text, next.location, end)
            if length == count { return next.location + length }
            at = next.location + length
        }
        return nil
    }

    /// The end of the tag or the `<address>` that starts at `start`.
    private static func tag(_ text: NSString, _ start: Int, _ end: Int) -> Int? {
        guard start + 1 < end else { return nil }
        switch text.character(at: start + 1) {
        case 0x2F, 0x21, 0x3F, 0x41...0x5A, 0x61...0x7A: break
        default: return nil
        }
        let close = text.range(of: ">", options: .literal, range: NSRange(start..<end))
        return close.location == NSNotFound ? nil : NSMaxRange(close)
    }

    /// The end of the "(address)" that starts at `start`.
    private static func address(_ text: NSString, _ start: Int, _ end: Int) -> Int? {
        var depth = 0, at = start
        while at < end {
            switch text.character(at: at) {
            case 0x5C: at += 1
            case 0x28: depth += 1
            case 0x29:
                depth -= 1
                if depth == 0 { return at + 1 }
            default: break
            }
            at += 1
        }
        return nil
    }

    private static func run(_ mark: unichar, _ range: Range<Int>, _ text: NSString, _ line: Range<Int>) -> Run {
        let before = range.lowerBound > line.lowerBound ? text.scalar(before: range.lowerBound) : nil
        let after = range.upperBound < line.upperBound ? text.scalar(at: range.upperBound) : nil
        let (spaceBefore, spaceAfter) = (before?.properties.isWhitespace ?? true, after?.properties.isWhitespace ?? true)
        let (signBefore, signAfter) = (before?.isSign ?? false, after?.isSign ?? false)
        let left = !spaceAfter && (!signAfter || spaceBefore || signBefore)
        let right = !spaceBefore && (!signBefore || spaceAfter || signAfter)
        let isStar = mark == 0x2A
        return Run(range: range, mark: mark, count: range.count,
                   opens: left && (isStar || !right || signBefore), closes: right && (isStar || !left || signAfter))
    }

    /// Finds the pairs, as "process emphasis" in the specification of
    /// CommonMark does.
    private mutating func match() {
        /// Below these no run of the kind can open.
        var floors: [Int: Int] = [:]
        for closer in runs.indices where runs[closer].closes {
            let kind = Int(runs[closer].mark) * 6 + (runs[closer].opens ? 3 : 0) + runs[closer].count % 3
            while !runs[closer].range.isEmpty {
                let floor = floors[kind] ?? 0
                guard let opener = (floor..<max(floor, closer)).last(where: { opens($0, closer) }) else {
                    floors[kind] = closer
                    break
                }
                let count = min(2, runs[opener].range.count, runs[closer].range.count)
                let open = runs[opener].range, close = runs[closer].range
                spans.append(Span(open: (open.upperBound - count)..<open.upperBound, close: close.lowerBound..<(close.lowerBound + count),
                                  emphasis: count == 2 ? .bold : .italic))
                runs[opener].range = open.lowerBound..<(open.upperBound - count)
                runs[closer].range = (close.lowerBound + count)..<close.upperBound
                for between in (opener + 1)..<closer { runs[between].isOut = true }
            }
        }
    }

    private func opens(_ opener: Int, _ closer: Int) -> Bool {
        let (a, b) = (runs[opener], runs[closer])
        guard a.opens, !a.isOut, !a.range.isEmpty, a.mark == b.mark else { return false }
        return !(a.closes || b.opens) || (a.count + b.count) % 3 != 0 || a.count % 3 == 0 && b.count % 3 == 0
    }

    // MARK: Asking

    /// The text of `part` without the marks at its ends. Nil where nothing
    /// may change: in code or an address, or over an end of one, and for
    /// marks alone.
    func core(of part: Range<Int>) -> Range<Int>? {
        var part = part
        for link in links where link.overlaps(part) { part = min(link.lowerBound, part.lowerBound)..<max(link.upperBound, part.upperBound) }
        guard !opaque.contains(where: { $0.overlaps(part) && !(part.lowerBound <= $0.lowerBound && $0.upperBound <= part.upperBound) }) else { return nil }
        var (lower, upper) = (part.lowerBound, part.upperBound)
        while let mark = mark(at: lower), lower < upper { lower = mark.upperBound }
        while let mark = mark(at: upper - 1), upper > lower { upper = mark.lowerBound }
        return lower < upper ? lower..<upper : nil
    }

    private func mark(at offset: Int) -> Range<Int>? {
        for span in spans {
            if span.open.contains(offset) { return span.open }
            if span.close.contains(offset) { return span.close }
        }
        return nil
    }

    func link(at caret: Int) -> Range<Int>? { links.first { $0.lowerBound < caret && caret < $0.upperBound } }

    /// The text whose marks a caret is in the middle of.
    func textOfMarks(around caret: Int) -> Range<Int>? {
        spans.first { span in [span.open, span.close].contains { $0.lowerBound < caret && caret < $0.upperBound } }?.text
    }

    /// The marks that make `text` bold or italic, none when it isn't.
    func marks(of emphasis: MarkdownEditing.Emphasis, around text: Range<Int>) -> [Range<Int>] {
        let around = spans.filter { $0.emphasis == emphasis && $0.text.lowerBound <= text.lowerBound && text.upperBound <= $0.text.upperBound }
        if !around.isEmpty { return around.flatMap { [$0.open, $0.close] } }
        // Marks at its two ends that Markdown takes for text, because of
        // what is beside them: foo**(bar)**.
        let count = emphasis == .bold ? 2 : 1
        for (left, right) in [(runs.last { $0.range.upperBound == text.lowerBound }, runs.first { $0.range.lowerBound == text.upperBound }),
                              (runs.first { $0.range.lowerBound == text.lowerBound }, runs.last { $0.range.upperBound == text.upperBound })] {
            guard let left, let right, left.mark == right.mark, left.range.upperBound < right.range.lowerBound,
                  emphasis.isIn(run: min(left.range.count, right.range.count)) else { continue }
            return [(left.range.upperBound - count)..<left.range.upperBound, right.range.lowerBound..<(right.range.lowerBound + count)]
        }
        return []
    }

    /// The marks of `emphasis` on text in `range`.
    func marks(of emphasis: MarkdownEditing.Emphasis, inside range: Range<Int>) -> [Range<Int>] {
        spans.filter { $0.emphasis == emphasis && range.lowerBound <= $0.all.lowerBound && $0.all.upperBound <= range.upperBound }
            .flatMap { [$0.open, $0.close] }.sorted { $0.lowerBound < $1.lowerBound }
    }

    /// `range` with all of the marked text that it holds a part of.
    func widened(_ range: Range<Int>) -> Range<Int> {
        var range = range, isDone = false
        while !isDone {
            isDone = true
            for span in spans where span.all.overlaps(range) {
                let isOutside = span.text.lowerBound <= range.lowerBound && range.upperBound <= span.text.upperBound
                let isInside = range.lowerBound <= span.all.lowerBound && span.all.upperBound <= range.upperBound
                guard !isOutside, !isInside else { continue }
                range = min(range.lowerBound, span.all.lowerBound)..<max(range.upperBound, span.all.upperBound)
                isDone = false
            }
        }
        return range
    }
}

private extension NSString {
    func scalar(at offset: Int) -> Unicode.Scalar? {
        let unit = character(at: offset)
        guard UTF16.isLeadSurrogate(unit), offset + 1 < length else { return Unicode.Scalar(unit) }
        return UTF16.decode(UTF16.EncodedScalar([unit, character(at: offset + 1)]))
    }

    func scalar(before offset: Int) -> Unicode.Scalar? {
        guard offset > 0 else { return nil }
        let isPair = offset > 1 && UTF16.isTrailSurrogate(character(at: offset - 1))
        return scalar(at: isPair ? offset - 2 : offset - 1)
    }
}

private extension Unicode.Scalar {
    /// A letter, a digit, or an accent on one.
    var isInWord: Bool {
        switch properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .decimalNumber, .letterNumber, .otherNumber, .nonspacingMark, .spacingMark: true
        default: false
        }
    }

    /// Punctuation, as CommonMark has it.
    var isSign: Bool {
        if isASCII { return (0x21...0x2F).contains(value) || (0x3A...0x40).contains(value) || (0x5B...0x60).contains(value) || (0x7B...0x7E).contains(value) }
        switch properties.generalCategory {
        case .connectorPunctuation, .dashPunctuation, .openPunctuation, .closePunctuation,
             .initialPunctuation, .finalPunctuation, .otherPunctuation: return true
        default: return false
        }
    }
}
