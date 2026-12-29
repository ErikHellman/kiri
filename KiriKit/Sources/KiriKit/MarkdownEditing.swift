import Foundation

/// What Return, Tab, ⇧Tab, Backspace and Paste do in the lists and quotes
/// of a Markdown text (`EditorController.markdown`), as a function of the
/// text and its lines so it can be tested without an editor. Made for one
/// key and gone after it: nothing here is kept up to date while the person
/// types, so no other key pays for it.
///
/// It reads the start of the caret's line and of the lines of its list. Only
/// for a line that has markup does it look for a fenced code block over it
/// (`isCode`), the one thing that takes longer in a longer text.
public final class MarkdownEditing {
    /// The most of a line that is read for its markup, in UTF-16 units.
    static let longestMarkup = 256
    /// How far up the other items of a list are looked for, in lines.
    static let farthestItem = 500
    /// Lines that start further into the text than this (UTF-16 units) count
    /// as being in no code block: to look would take too long for a key.
    public static let codeLimit = 256 * 1024

    private let text: NSString
    private let lines: LineIndex
    /// The fenced code block that is open at the start of `scanned`. Carets
    /// down the text go on from there.
    private var fence: (mark: unichar, count: Int)?
    private var scanned = 0

    public init(text: NSString, lines: LineIndex) {
        self.text = text
        self.lines = lines
    }

    // MARK: The markup of a line

    /// What a line starts with. Offsets are from the start of the line.
    struct Markup: Equatable {
        /// How many ">", and where what they quote starts.
        var quotes = 0
        var quoteEnd = 0
        /// The list marker ("-", "12."), empty when the line has none.
        var marker = 0..<0
        /// What a numbered item's is.
        var number: Int?
        /// The spaces after it; one when it has more than Markdown takes for
        /// the marker's.
        var gap = 0..<0
        var isTask = false
        /// Where the text of the line starts.
        var textStart = 0
        /// How far in from the quote the marker (or the text) is, and the
        /// text after the marker. A tab goes to the next fourth column.
        var column = 0
        var textColumn = 0
        /// There is no text.
        var isBlank = true

        var isItem: Bool { !marker.isEmpty }
    }

    func markup(ofLine line: Int) -> Markup {
        let range = lines.range(ofLine: line)
        let count = min(range.count, Self.longestMarkup)
        guard count > 0 else { return Markup() }
        return withUnsafeTemporaryAllocation(of: unichar.self, capacity: count) { units in
            guard let base = units.baseAddress else { return Markup() }
            text.getCharacters(base, range: NSRange(location: range.lowerBound, length: count))
            var found = Markup()
            var at = 0
            func skipBlanks() { while at < count, Self.isBlank(units[at]) { at += 1 } }
            skipBlanks()
            while at < count, units[at] == 0x3E { // >
                found.quotes += 1
                at += 1
                if at < count, Self.isBlank(units[at]) { at += 1 }
                found.quoteEnd = at
                skipBlanks()
            }
            found.column = Self.column(after: units[found.quoteEnd..<at], from: 0)
            found.textStart = at
            found.isBlank = at == range.count
            guard let marker = Self.marker(in: units[at..<count], whole: count == range.count) else { return found }

            found.marker = marker.range
            found.number = marker.number
            at = marker.range.upperBound
            let gap = at
            skipBlanks()
            let end = found.column + marker.range.count
            let wide = Self.column(after: units[gap..<at], from: end) - end
            found.isBlank = at == range.count
            found.gap = wide > 4 || found.isBlank ? gap..<(gap + 1) : gap..<at
            found.textColumn = wide > 4 || found.isBlank ? end + 1 : end + wide
            // [ ], [x]
            if at + 3 <= count, units[at] == 0x5B, units[at + 2] == 0x5D, [0x20, 0x78, 0x58].contains(units[at + 1]),
               at + 3 == count || Self.isBlank(units[at + 3]) {
                found.isTask = true
                at += 3
                skipBlanks()
                found.isBlank = at == range.count
            }
            found.textStart = at
            return found
        }
    }

    private static func isBlank(_ unit: unichar) -> Bool { unit == 0x20 || unit == 0x09 }

    private static func column(after blanks: Slice<UnsafeMutableBufferPointer<unichar>>, from start: Int) -> Int {
        blanks.reduce(start) { $1 == 0x09 ? ($0 / 4 + 1) * 4 : $0 + 1 }
    }

    /// The list marker `units` start with: "-", "*" or "+", or up to nine
    /// digits and "." or ")", and a space after it. `whole`: they are all of
    /// the line, which can then be one across the page ("* * *").
    private static func marker(in units: Slice<UnsafeMutableBufferPointer<unichar>>, whole: Bool) -> (range: Range<Int>, number: Int?)? {
        guard let first = units.first else { return nil }
        var at = units.startIndex
        var number: Int?
        if first == 0x2D || first == 0x2A || first == 0x2B {
            if whole, first != 0x2B, units.allSatisfy({ $0 == first || isBlank($0) }), units.count(where: { $0 == first }) > 2 { return nil }
            at += 1
        } else {
            var value = 0
            while at < units.endIndex, at - units.startIndex < 9, (0x30...0x39).contains(units[at]) {
                value = value * 10 + Int(units[at] - 0x30)
                at += 1
            }
            guard at > units.startIndex, at < units.endIndex, units[at] == 0x2E || units[at] == 0x29 else { return nil }
            at += 1
            number = value
        }
        guard at < units.endIndex, isBlank(units[at]) else { return nil }
        return (units.startIndex..<at, number)
    }

    private func string(_ range: Range<Int>, ofLine line: Int) -> String {
        text.substring(with: NSRange(location: lines.starts[line] + range.lowerBound, length: range.count))
    }

    // MARK: Code

    /// `line` is in a fenced code block, where "- " is no list. The text over
    /// it is read in blocks, and only the start of each line is looked at:
    /// the line index says where the next one is.
    func isCode(line: Int) -> Bool {
        let starts = lines.starts, end = starts[line]
        guard end <= Self.codeLimit else { return false }
        if end < scanned { (fence, scanned) = (nil, 0) }
        var above = lines.line(at: scanned)
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(max(1, end - scanned), 1 << 14)) { units in
            guard let base = units.baseAddress else { return }
            while scanned < end {
                let block = scanned..<min(scanned + units.count, end)
                text.getCharacters(base, range: NSRange(block))
                while scanned < block.upperBound {
                    // What a fence can be after: spaces, quotes and list
                    // markers. They can go on in the next block.
                    while scanned < block.upperBound, Self.canPrecedeFence(units[scanned - block.lowerBound]) { scanned += 1 }
                    if scanned == block.upperBound { break }
                    let unit = units[scanned - block.lowerBound]
                    if unit == 0x60 || unit == 0x7E { fence(at: scanned, line: above) }
                    above += 1
                    scanned = starts[above]
                }
            }
        }
        return fence != nil
    }

    private static func canPrecedeFence(_ unit: unichar) -> Bool {
        switch unit {
        case 0x20, 0x09, 0x3E, 0x2D, 0x2A, 0x2B, 0x2E, 0x29, 0x30...0x39: true
        default: false
        }
    }

    /// The text of `line` starts at `start` with "`" or "~": it may open a
    /// code block or close the one that is open. A long text has thousands of
    /// these lines, so this makes no strings.
    private func fence(at start: Int, line: Int) {
        let range = lines.range(ofLine: line), mark = text.character(at: start)
        var at = start
        while at < range.upperBound, text.character(at: at) == mark { at += 1 }
        let count = at - start
        guard count >= 3 else { return }
        let rest = at..<min(range.upperBound, at + Self.longestMarkup)
        // (Nothing but quotes and spaces: not "-```" and "2026```", which are text.)
        let isAlone = (range.lowerBound..<start).allSatisfy { Self.isBlank(text.character(at: $0)) || text.character(at: $0) == 0x3E }
        if let open = fence {
            if isAlone, mark == open.mark, count >= open.count,
               rest.allSatisfy({ Unicode.Scalar(text.character(at: $0))?.properties.isWhitespace == true }) { fence = nil }
        } else if mark == 0x7E || !rest.contains(where: { text.character(at: $0) == 0x60 }) {
            if isAlone { fence = (mark, count); return }
            let markup = markup(ofLine: line)
            if markup.isItem, markup.textStart <= start - range.lowerBound { fence = (mark, count) }
        }
    }

    // MARK: The list around a line

    /// Goes up from `line` over the lines of the same list and quote. `body`
    /// gets the items, and says when to stop.
    private func itemsAbove(_ line: Int, quotes: Int, _ body: (Int, Markup) -> Bool) {
        // Text that is not in an item says that only items it can be in
        // are of this list.
        var widest = Int.max
        for above in stride(from: line - 1, through: max(0, line - Self.farthestItem), by: -1) {
            let markup = markup(ofLine: above)
            guard markup.quotes == quotes else { return }
            if markup.isItem {
                if markup.textColumn <= widest, body(above, markup) { return }
            } else if !markup.isBlank {
                widest = min(widest, markup.column)
                if widest < 2 { return }
            }
        }
    }

    /// The item that the item on `line` is in.
    private func parent(of line: Int, _ markup: Markup) -> (line: Int, markup: Markup)? {
        var found: (Int, Markup)?
        itemsAbove(line, quotes: markup.quotes) { above, item in
            guard item.column < markup.column else { return false }
            found = (above, item)
            return true
        }
        return found
    }

    /// The item before the one on `line`, at its level, and the last of the
    /// items in that.
    private func previous(of line: Int, _ markup: Markup) -> (item: (line: Int, markup: Markup)?, child: (line: Int, markup: Markup)?) {
        var item: (line: Int, markup: Markup)?, child: (line: Int, markup: Markup)?
        itemsAbove(line, quotes: markup.quotes) { above, found in
            if found.column > markup.column {
                if found.column < child?.markup.column ?? .max { child = (above, found) }
                return false
            }
            if found.column == markup.column { item = (above, found) }
            return true
        }
        return (item, item == nil ? nil : child)
    }

    /// The markup of a new item after the one on `line`, without its quote.
    private func next(after line: Int, _ markup: Markup) -> String {
        var marker = string(markup.marker, ofLine: line)
        if let number = markup.number {
            // A list with the same number at every item keeps it.
            let before = previous(of: line, markup).item?.markup.number
            if before != number, number < 999_999_999 {
                let digits = String(number + 1), old = marker.count - 1
                // (01. goes on with 02.)
                let zeros = marker.hasPrefix("0") ? max(0, old - digits.count) : 0
                marker = String(repeating: "0", count: zeros) + digits + marker.suffix(1)
            }
        }
        return string(markup.quoteEnd..<markup.marker.lowerBound, ofLine: line) + marker
            + string(markup.gap, ofLine: line) + (markup.isTask ? "[ ] " : "")
    }

    // MARK: The keys

    /// Return in place of `selection`: the edit that goes on with the list
    /// or the quote, or on an item with no text ends it. Nil where Return is
    /// only a line break.
    public func newline(replacing selection: Range<Int>) -> TextEdit? {
        let line = lines.line(at: selection.lowerBound), range = lines.range(ofLine: line)
        let markup = markup(ofLine: line)
        guard markup.isItem || markup.quotes > 0, selection.lowerBound >= range.lowerBound + markup.textStart,
              !isCode(line: line) else { return nil }
        if markup.isBlank, selection.isEmpty {
            guard markup.isItem else { return TextEdit(range, "") }
            return outward(line, markup) ?? TextEdit((range.lowerBound + markup.quoteEnd)..<range.upperBound, "")
        }
        // The spaces between two words don't go along to the new line.
        var end = selection.upperBound
        while end < text.length, Self.isBlank(text.character(at: end)) { end += 1 }
        let quote = string(0..<markup.quoteEnd, ofLine: line)
        return TextEdit(selection.lowerBound..<end, "\n" + quote + (markup.isItem ? next(after: line, markup) : ""))
    }

    /// The caret is in an item that has no text yet, after its marker: Tab
    /// and ⇧Tab change its level (`nesting`).
    public func isEmptyItem(at caret: Int) -> Bool {
        let line = lines.line(at: caret), markup = markup(ofLine: line)
        return markup.isItem && markup.isBlank && caret >= lines.starts[line] + markup.gap.upperBound && !isCode(line: line)
    }

    /// Tab (`deeper`) or ⇧Tab in an item with no text (`isEmptyItem`): the
    /// edit that puts it into the item before it, or takes it out of the one
    /// it is in. Nil when there is none.
    public func nesting(at caret: Int, deeper: Bool, indent: IndentStyle) -> TextEdit? {
        let line = lines.line(at: caret), markup = markup(ofLine: line)
        guard deeper else { return outward(line, markup) }
        let (previous, child) = previous(of: line, markup)
        guard let previous else { return nil }
        let start = lines.starts[line] + markup.quoteEnd, end = lines.range(ofLine: line).upperBound
        if let child { return TextEdit(start..<end, next(after: child.line, child.markup)) }
        // One level of the file's indentation, where Markdown takes that for
        // a level: from under the text of the item before to three further.
        let item = previous.markup
        let level = switch indent {
        case .tabs: (item.column / 4 + 1) * 4
        case .spaces(let width): item.column + width
        }
        let fits = (item.textColumn...(item.textColumn + 3)).contains(level)
        let inward = string(item.quoteEnd..<item.marker.lowerBound, ofLine: previous.line)
            + (fits ? indent.unit : String(repeating: " ", count: item.textColumn - item.column))
        let marker = string(markup.marker, ofLine: line)
        return TextEdit(start..<end, inward + (markup.number == nil ? marker : "1" + marker.suffix(1)) + " " + (markup.isTask ? "[ ] " : ""))
    }

    /// The item with no text on `line` becomes the next one of the list
    /// that its list is in.
    private func outward(_ line: Int, _ markup: Markup) -> TextEdit? {
        guard let parent = parent(of: line, markup) else { return nil }
        let range = lines.range(ofLine: line)
        return TextEdit((range.lowerBound + markup.quoteEnd)..<range.upperBound, next(after: parent.line, parent.markup))
    }

    /// Backspace right after a list marker or a ">": all of it, in front of
    /// `caret`. Nil anywhere else.
    public func markup(before caret: Int) -> Range<Int>? {
        let line = lines.line(at: caret), start = lines.starts[line]
        guard caret > start, caret - start <= Self.longestMarkup else { return nil }
        let markup = markup(ofLine: line)
        guard caret == start + markup.textStart, !isCode(line: line) else { return nil }
        if markup.isItem { return (start + markup.marker.lowerBound)..<caret }
        guard markup.quotes > 0, markup.quoteEnd == markup.textStart else { return nil }
        let quote = text.range(of: ">", options: .backwards, range: NSRange(start..<caret))
        return quote.location == NSNotFound ? nil : quote.location..<caret
    }

    /// Paste of `pasted` over `selection`: with a web address and nothing
    /// else on the clipboard, the selected text becomes a link to it. Nil for
    /// anything else.
    public func link(_ selection: Range<Int>, to pasted: String) -> String? {
        guard !selection.isEmpty, pasted.utf16.count < 4096 else { return nil }
        let address = pasted.trimmingCharacters(in: .whitespacesAndNewlines)
        let line = lines.line(at: selection.lowerBound)
        guard Self.isAddress(address), selection.upperBound <= lines.range(ofLine: line).upperBound else { return nil }
        let selected = text.substring(with: NSRange(selection))
        // An address goes in place of another, also of a link's own.
        guard !Self.isAddress(selected), !selected.contains(where: { "[]".contains($0) }), !selected.allSatisfy(\.isWhitespace),
              selection.lowerBound < 2 || text.substring(with: NSRange(location: selection.lowerBound - 2, length: 2)) != "](",
              !isCode(line: line) else { return nil }
        return "[\(selected)](" + (address.contains { "()".contains($0) } ? "<\(address)>" : address) + ")"
    }

    private static func isAddress(_ text: String) -> Bool {
        let lower = text.prefix(8).lowercased()
        guard let scheme = ["https://", "http://"].first(where: { lower.hasPrefix($0) }), text.count > scheme.count else { return false }
        return !text.contains { $0.isWhitespace || "<>\"\\".contains($0) }
    }
}

extension MultiCaret {
    /// An edit for each caret, asked for down the text.
    public func replacing(_ edit: (Caret) -> TextEdit) -> Change? {
        let down = ordered
        let edits = down.map(edit)
        let ranges = Dictionary(uniqueKeysWithValues: zip(down.map(\.id), edits.map(\.range)))
        return replacing(range: { ranges[$0.id] ?? $0.range }, with: { _, n in edits[n].text })
    }
}
