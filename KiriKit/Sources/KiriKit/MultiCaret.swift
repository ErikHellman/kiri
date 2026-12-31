import Foundation

/// Several carets in one text (Edit ▸ Multi-Line Editing), as a function of
/// the text and its lines so it can be tested without an editor: adding
/// carets above and below, moving them, and turning one key into the edits
/// it makes at every caret and where the carets are after it. Offsets are
/// UTF-16, as `LineIndex`'s and NSTextView's are.
///
/// The first caret is the main one, the one the person started from: the
/// text view's own selection. Carets that meet become one.
public struct MultiCaret: Equatable, Sendable {
    /// Which side of the others a caret is added on.
    public enum Step: Sendable { case above, below }

    public struct Caret: Equatable, Identifiable, Sendable {
        /// Stays with the caret as it moves.
        public let id: Int
        /// Where its selection began, and the end that moves.
        public fileprivate(set) var anchor: Int
        public fileprivate(set) var head: Int
        /// Which way it was added, and the caret it was added from; nil for
        /// the first caret and one put somewhere with the mouse.
        public let step: Step?
        public let parent: Int?
        /// The columns it would be at if its line were long enough, while
        /// it goes from line to line; nil for those it is at.
        fileprivate var wanted: Columns?

        public var range: Range<Int> { min(anchor, head)..<max(anchor, head) }
        public var isEmpty: Bool { anchor == head }
    }

    fileprivate struct Columns: Equatable, Sendable {
        var anchor: Int
        var head: Int
    }

    /// The text the carets are in.
    public struct Document {
        public let text: NSString
        public let lines: LineIndex
        /// How many letters wide a tab stop is on screen.
        public let tabWidth: Int

        public init(text: NSString, lines: LineIndex, tabWidth: Int) {
            self.text = text
            self.lines = lines
            self.tabWidth = max(1, tabWidth)
        }
    }

    /// What a key does: the edits, and the carets after them.
    public struct Change: Equatable, Sendable {
        public let edits: TextEdits
        public let carets: MultiCaret
    }

    /// In the order they were added.
    public private(set) var carets: [Caret]
    private var nextID = 1

    public init(anchor: Int, head: Int) {
        carets = [Caret(id: 0, anchor: anchor, head: head, step: nil, parent: nil)]
    }

    public var main: Caret { carets[0] }
    public var newest: Caret { carets[carets.count - 1] }
    /// Down the text.
    public var ordered: [Caret] { carets.sorted { ($0.range.lowerBound, $0.range.upperBound) < ($1.range.lowerBound, $1.range.upperBound) } }

    /// The lines (0-based) the carets are on.
    public func caretLines(_ lines: LineIndex) -> Set<Int> { Set(carets.map { lines.line(at: $0.head) }) }

    // MARK: Adding and removing

    /// Adds a caret on the line above the topmost one or below the lowest,
    /// in the same column (or at the end of a line too short for it). A
    /// step back the other way takes the newest caret away instead. False
    /// when there is no line to add one on.
    public mutating func add(_ step: Step, in document: Document) -> Bool {
        if carets.count > 1, let taken = newest.step, taken != step {
            carets.removeLast()
            return true
        }
        let lines = document.lines
        guard let source = carets.indices.min(by: { step == .above ? carets[$0].head < carets[$1].head : carets[$0].head > carets[$1].head })
        else { return false }
        let from = carets[source]
        let line = lines.line(at: from.head) + (step == .above ? -1 : 1)
        guard line >= 0, line < lines.lineCount else { return false }
        var wanted = from.wanted ?? document.columns(of: from)
        carets[source].wanted = wanted
        // A selection on one line is repeated on the next; one over
        // several gives a caret under its end.
        if lines.line(at: from.anchor) != lines.line(at: from.head) { wanted.anchor = wanted.head }
        var new = Caret(id: nextID, anchor: document.offset(line: line, column: wanted.anchor),
                        head: document.offset(line: line, column: wanted.head), step: step, parent: from.id)
        new.wanted = wanted
        nextID += 1
        carets.append(new)
        merge()
        return true
    }

    /// A click with ⌃⇧: a caret at `offset`, or the one that is there gone
    /// (but never the last one).
    public mutating func toggle(at offset: Int) {
        if let there = carets.firstIndex(where: { $0.range.lowerBound <= offset && offset <= $0.range.upperBound }) {
            if carets.count > 1 { carets.remove(at: there) }
            return
        }
        carets.append(Caret(id: nextID, anchor: offset, head: offset, step: nil, parent: nil))
        nextID += 1
    }

    /// Carets that overlap, or stand at the same place, become the older one.
    private mutating func merge() {
        guard carets.count > 1 else { return }
        let order = carets.indices.sorted { (carets[$0].range.lowerBound, carets[$0].range.upperBound) < (carets[$1].range.lowerBound, carets[$1].range.upperBound) }
        var gone = Set<Int>()
        var kept = order[0]
        for next in order.dropFirst() {
            let a = carets[kept].range, b = carets[next].range
            guard b.lowerBound < a.upperBound || b.lowerBound == a.upperBound && (a.isEmpty || b.isEmpty) else {
                kept = next
                continue
            }
            let (older, newer) = kept < next ? (kept, next) : (next, kept)
            let union = a.lowerBound..<max(a.upperBound, b.upperBound)
            if union != carets[older].range {
                // It keeps the end it is extended at, its own or the other's.
                let backward = carets[older].isEmpty ? carets[newer].head < carets[newer].anchor : carets[older].head < carets[older].anchor
                carets[older].anchor = backward ? union.upperBound : union.lowerBound
                carets[older].head = backward ? union.lowerBound : union.upperBound
                carets[older].wanted = nil
            }
            gone.insert(newer)
            kept = older
        }
        guard !gone.isEmpty else { return }
        carets = carets.indices.filter { !gone.contains($0) }.map { carets[$0] }
    }

    // MARK: Moving

    public enum Move: Sendable { case left, right, lineStart, lineEnd, up, down }

    /// Moves every caret, or with `extending` the end of its selection. Up
    /// and down the carets go together: none moves when one of them has no
    /// line to go to.
    public mutating func move(_ move: Move, extending: Bool = false, in document: Document) {
        let lines = document.lines
        switch move {
        case .left, .right:
            for i in carets.indices {
                if !extending, !carets[i].isEmpty {
                    // To the end of the selection on that side.
                    let end = move == .left ? carets[i].range.lowerBound : carets[i].range.upperBound
                    place(i, end, extending: false)
                } else {
                    let head = carets[i].head
                    place(i, move == .left ? document.before(head) : document.after(head), extending: extending)
                }
            }
            merge()
        case .lineStart, .lineEnd:
            self.move(extending: extending) { head in
                let line = lines.range(ofLine: lines.line(at: head))
                return move == .lineStart ? line.lowerBound : line.upperBound
            }
        case .up, .down:
            let step = move == .up ? -1 : 1
            guard carets.allSatisfy({ (0..<lines.lineCount).contains(lines.line(at: $0.head) + step) }) else { return }
            for i in carets.indices {
                let wanted = carets[i].wanted ?? document.columns(of: carets[i])
                let to = document.offset(line: lines.line(at: carets[i].head) + step, column: wanted.head)
                place(i, to, extending: extending)
                carets[i].wanted = Columns(anchor: extending ? wanted.anchor : wanted.head, head: wanted.head)
            }
            merge()
        }
    }

    /// Moves every caret to where `destination` says from its head.
    public mutating func move(extending: Bool, to destination: (Int) -> Int) {
        for i in carets.indices { place(i, destination(carets[i].head), extending: extending) }
        merge()
    }

    private mutating func place(_ i: Int, _ head: Int, extending: Bool) {
        carets[i].head = head
        if !extending { carets[i].anchor = head }
        carets[i].wanted = nil
    }

    // MARK: Editing

    /// Puts `texts` in place of `range` at every caret: one text for all of
    /// them, or one for each down the text. Where two ranges overlap
    /// the lower one gives way. Nil when that changes nothing.
    ///
    /// The carets are then after what was put in, or with `selecting` those
    /// that had a selection have the new text selected.
    public func replacing(with texts: [String], selecting: Bool = false, range: (Caret) -> Range<Int> = \.range) -> Change? {
        assert(texts.count == 1 || texts.count == carets.count, "a text for each caret")
        return replacing(selecting: selecting, range: range) { _, n in texts.count == 1 ? texts[0] : texts[n] }
    }

    /// The same with the text that goes in worked out for each range (and
    /// which caret down the text it is).
    public func replacing(selecting: Bool = false, range: (Caret) -> Range<Int>, with text: (Range<Int>, Int) -> String) -> Change? {
        let order = carets.indices.sorted { (carets[$0].range.lowerBound, carets[$0].range.upperBound) < (carets[$1].range.lowerBound, carets[$1].range.upperBound) }
        var after = self
        var edits: [TextEdit] = []
        var last = 0, delta = 0
        for (n, i) in order.enumerated() {
            let wanted = range(carets[i])
            let lower = max(wanted.lowerBound, last), upper = max(wanted.upperBound, lower)
            let edit = TextEdit(lower..<upper, text(lower..<upper, n))
            let start = lower + delta
            delta += edit.delta
            last = upper
            after.place(i, start + edit.text.utf16.count, extending: false)
            if selecting, !carets[i].isEmpty { after.carets[i].anchor = start }
            if !edit.range.isEmpty || !edit.text.isEmpty { edits.append(edit) }
        }
        guard !edits.isEmpty else { return nil }
        after.merge()
        return Change(edits: TextEdits(edits), carets: after)
    }

    /// Edits around the carets, of which they stay where they are in the
    /// text: `edits` for all of them, down the text, and for each caret (by
    /// its id) what gives its two ends after them.
    func keeping(_ edits: [TextEdit], selection: (Caret, TextEdits) -> Range<Int>) -> Change? {
        guard !edits.isEmpty else { return nil }
        let all = TextEdits(edits)
        var after = self
        for i in carets.indices {
            let backward = carets[i].head < carets[i].anchor, range = selection(carets[i], all)
            after.carets[i].anchor = backward ? range.upperBound : range.lowerBound
            after.carets[i].head = backward ? range.lowerBound : range.upperBound
            after.carets[i].wanted = nil
        }
        after.merge()
        return Change(edits: all, carets: after)
    }

    /// Deletes every caret's selection, or where it has none `range`.
    public func deleting(_ range: (Caret) -> Range<Int>) -> Change? {
        replacing(with: [""]) { $0.isEmpty ? range($0) : $0.range }
    }

    /// Someone else changed the text: `old` of it was replaced by
    /// `newLength` characters.
    public mutating func textEdited(old: Range<Int>, newLength: Int) {
        let edits = TextEdits([TextEdit(old, String(repeating: " ", count: newLength))])
        for i in carets.indices {
            carets[i].anchor = edits.moved(carets[i].anchor)
            carets[i].head = edits.moved(carets[i].head)
            carets[i].wanted = nil
        }
        merge()
    }

    // MARK: Copy and paste

    /// Every caret's selection, one under the other; nil when nothing is
    /// selected.
    public func selectedText(in text: NSString) -> String? {
        guard carets.contains(where: { !$0.isEmpty }) else { return nil }
        return ordered.map { text.substring(with: NSRange($0.range)) }.joined(separator: "\n")
    }

    /// What a paste of `text` puts at each of `count` carets: its lines, one
    /// each, when there are as many (a line break at its very end is no
    /// line); otherwise all of it at every caret.
    public static func spread(_ text: String, over count: Int) -> [String] {
        let text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var lines = text.components(separatedBy: "\n")
        if lines.count == count { return lines }
        if lines.last?.isEmpty == true { lines.removeLast() }
        return lines.count == count ? lines : [text]
    }

    // MARK: Whole lines

    /// The lines the carets and their selections touch, down the text. A
    /// selection that ends at a line start doesn't take that line along.
    func touchedLines(_ lines: LineIndex) -> [Int] {
        var touched = Set<Int>()
        for caret in carets {
            let range = caret.range
            let first = lines.line(at: range.lowerBound)
            var last = lines.line(at: range.upperBound)
            if last > first, lines.starts[last] == range.upperBound { last -= 1 }
            touched.formUnion(first...last)
        }
        return touched.sorted()
    }

    /// Shift Right and Left: every line a caret is on gets one more or one
    /// less of the file's indentation. Blank lines stay blank, unless the
    /// carets are on nothing else.
    public func shifting(right: Bool, indent: IndentStyle, in document: Document) -> Change? {
        let touched = touchedLines(document.lines)
        let allBlank = touched.allSatisfy { document.lines.range(ofLine: $0).isEmpty }
        let edits: [TextEdit] = touched.compactMap { number in
            let line = document.lines.range(ofLine: number), start = line.lowerBound
            if right { return line.isEmpty && !allBlank ? nil : TextEdit(start..<start, indent.unit) }
            if !line.isEmpty, document.text.character(at: start) == 0x09 { return TextEdit(start..<(start + 1), "") }
            var end = start
            while end < line.upperBound, end - start < indent.width, document.text.character(at: end) == 0x20 { end += 1 }
            return end > start ? TextEdit(start..<end, "") : nil
        }
        guard !edits.isEmpty else { return nil }
        let all = TextEdits(edits)
        var after = self
        for i in carets.indices {
            // A selection from a line's start keeps the indentation in it.
            let caret = carets[i], lower = caret.range.lowerBound
            after.carets[i].anchor = all.moved(caret.anchor, stays: !caret.isEmpty && caret.anchor == lower)
            after.carets[i].head = all.moved(caret.head, stays: !caret.isEmpty && caret.head == lower)
            after.carets[i].wanted = nil
        }
        after.merge()
        return Change(edits: all, carets: after)
    }

    /// Tab indents the lines the carets are on, rather than typing: a
    /// selection reaches over a line's end, or holds all the text of a line.
    public func tabIndentsLines(in document: Document) -> Bool {
        carets.contains { caret in
            guard !caret.isEmpty else { return false }
            let range = caret.range
            let line = document.lines.range(ofLine: document.lines.line(at: range.lowerBound))
            guard range.upperBound >= line.upperBound else { return false }
            if range.upperBound > line.upperBound { return true }
            return (line.lowerBound..<range.lowerBound).allSatisfy { [0x20, 0x09].contains(document.text.character(at: $0)) }
        }
    }

    /// Tab where it types: at every caret a tab, or the spaces to the next
    /// level of the file's indentation.
    public func tabbing(indent: IndentStyle, in document: Document) -> Change? {
        guard case .spaces(let width) = indent, width > 0 else { return replacing(with: ["\t"]) }
        // What the carets before it on its line push a caret to the right.
        var line = -1, pushed = 0
        return replacing(range: \.range) { range, _ in
            let on = document.lines.line(at: range.lowerBound)
            if on != line { (line, pushed) = (on, 0) }
            let column = document.column(of: range.lowerBound)
            let count = width - (column + pushed) % width
            pushed += count - (document.column(of: range.upperBound) - column)
            return String(repeating: " ", count: count)
        }
    }

    /// Toggle Comment on every line a caret is on, all of them one way:
    /// commented, or uncommented when every one that isn't blank is.
    public func togglingComment(_ syntax: CommentSyntax, in document: Document) -> Change? {
        let touched = touchedLines(document.lines)
        let ranges = touched.map { document.lines.range(ofLine: $0) }
        let old = ranges.map { document.text.substring(with: NSRange($0)) }
        // The lines by themselves, one under the other, and the carets in them.
        let block = LineIndex(old.joined(separator: "\n"))
        func inBlock(_ offset: Int) -> Int {
            let line = document.lines.line(at: offset)
            guard let n = touched.lastIndex(where: { $0 <= line }) else { return 0 }
            return block.starts[n] + min(offset - ranges[n].lowerBound, ranges[n].count)
        }
        let selections = carets.map { inBlock($0.range.lowerBound)..<inBlock($0.range.upperBound) }
        guard let result = CommentToggle.toggle(old.joined(separator: "\n"), syntax: syntax, selections: selections) else { return nil }
        let new = result.text.components(separatedBy: "\n")
        guard new.count == old.count else { return nil }
        let edits = zip(ranges, zip(old, new)).compactMap { range, texts in texts.0 == texts.1 ? nil : TextEdit(range, texts.1) }
        guard !edits.isEmpty else { return nil }

        // Where each of the lines starts now, in the text and in the block.
        let newBlock = LineIndex(result.text)
        var starts: [Int] = []
        var delta = 0
        for (n, range) in ranges.enumerated() {
            starts.append(range.lowerBound + delta)
            delta += new[n].utf16.count - range.count
        }
        func inText(_ offset: Int) -> Int {
            let line = newBlock.line(at: offset)
            return starts[line] + offset - newBlock.starts[line]
        }
        var after = self
        for (i, selection) in result.selections.enumerated() {
            let backward = carets[i].head < carets[i].anchor
            let lower = inText(selection.lowerBound), upper = inText(selection.upperBound)
            after.carets[i].anchor = backward ? upper : lower
            after.carets[i].head = backward ? lower : upper
            after.carets[i].wanted = nil
        }
        after.merge()
        return Change(edits: TextEdits(edits), carets: after)
    }
}

extension MultiCaret.Document {
    /// The end of the character after `offset`, or the text's end. (A
    /// character is what a person sees as one: an emoji, a letter with its
    /// accents.)
    public func after(_ offset: Int) -> Int {
        offset < text.length ? NSMaxRange(text.rangeOfComposedCharacterSequence(at: offset)) : text.length
    }

    /// The start of the character before `offset`, or the text's start.
    public func before(_ offset: Int) -> Int {
        offset > 0 ? text.rangeOfComposedCharacterSequence(at: offset - 1).location : 0
    }

    /// The column after the character at `offset` when it starts at
    /// `column`: a tab goes to the next tab stop, anything else is one wide.
    private func step(_ column: Int, _ offset: Int) -> Int {
        text.character(at: offset) == 0x09 ? (column / tabWidth + 1) * tabWidth : column + 1
    }

    /// The column `offset` is at on screen (without wrapping), from 0.
    func column(of offset: Int) -> Int {
        var at = lines.starts[lines.line(at: offset)]
        var column = 0
        while at < offset {
            column = step(column, at)
            at = after(at)
        }
        return column
    }

    fileprivate func columns(of caret: MultiCaret.Caret) -> MultiCaret.Columns {
        MultiCaret.Columns(anchor: column(of: caret.anchor), head: column(of: caret.head))
    }

    /// The place in a line nearest to `column`: its end when it is shorter.
    func offset(line: Int, column: Int) -> Int {
        let range = lines.range(ofLine: line)
        var at = range.lowerBound
        var here = 0
        while at < range.upperBound, here < column {
            let next = step(here, at)
            // Inside a tab: the nearer side of it.
            if next > column, column - here <= next - column { break }
            at = min(after(at), range.upperBound)
            here = next
        }
        return at
    }
}
