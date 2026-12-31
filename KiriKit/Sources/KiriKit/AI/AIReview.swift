import Foundation

/// A change as the person sees it before it is made: the lines that go, the
/// lines that come, and a few around them, with the words marked that
/// differ. A model can change one word of a paragraph and say nothing
/// about it.
public struct AIReview: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public enum Kind: Equatable, Sendable {
            case kept, removed, added
            /// Lines between two changes that don't show: how many.
            case gap(Int)
        }

        public let kind: Kind
        public let text: String
        /// What differs in `text` from the line it was or becomes (UTF-16).
        public let marks: [Range<Int>]

        public init(kind: Kind, text: String = "", marks: [Range<Int>] = []) {
            self.kind = kind
            self.text = text
            self.marks = marks
        }
    }

    public let rows: [Row]
    /// How many lines go and come.
    public let removed: Int
    public let added: Int

    /// The lines that show around a change.
    public static let context = 1

    public var isEmpty: Bool { removed == 0 && added == 0 }

    /// What `edit` does to `document`.
    public init(_ edit: TextEdit, in document: String) {
        let text = document as NSString
        // Whole lines, and the ones next to them.
        let lines = text.lineRange(for: NSRange(edit.range))
        var start = lines.location, end = NSMaxRange(lines)
        for _ in 0..<Self.context {
            if start > 0 { start = text.lineRange(for: NSRange(location: start - 1, length: 0)).location }
            if end < text.length { end = NSMaxRange(text.lineRange(for: NSRange(location: end, length: 0))) }
        }
        let old = text.substring(with: NSRange(location: start, length: end - start))
        let new = (old as NSString).replacingCharacters(in: NSRange(location: edit.range.lowerBound - start, length: edit.range.count), with: edit.text)
        self.init(old: old, new: new)
    }

    public init(old: String, new: String) {
        var oldLines = GitChanges.lines(of: old), newLines = GitChanges.lines(of: new)
        // (The empty line after a last newline is no line to look at.)
        if oldLines.last?.isEmpty == true, newLines.last?.isEmpty == true {
            oldLines.removeLast()
            newLines.removeLast()
        }
        if old.isEmpty { oldLines = [] }
        if new.isEmpty { newLines = [] }
        let changes = GitChanges(originalLines: oldLines, lines: newLines).changes
        var rows: [Row] = [], at = 0
        func keep(_ range: Range<Int>, first: Bool, last: Bool) {
            let head = first ? 0 : min(Self.context, range.count)
            let tail = last ? 0 : min(Self.context, range.count - head)
            rows += newLines[range.lowerBound..<(range.lowerBound + head)].map { Row(kind: .kept, text: $0) }
            let hidden = range.count - head - tail
            if hidden > 0, !first, !last { rows.append(Row(kind: .gap(hidden))) }
            rows += newLines[(range.upperBound - tail)..<range.upperBound].map { Row(kind: .kept, text: $0) }
        }
        for (i, change) in changes.enumerated() {
            keep(at..<change.lines.lowerBound, first: i == 0, last: false)
            let was = Array(oldLines[change.original]), becomes = Array(newLines[change.lines])
            let marks = WordChanges(old: was.joined(separator: "\n"), new: becomes.joined(separator: "\n"))
            rows += Self.rows(.removed, was, marks.removed) + Self.rows(.added, becomes, marks.added)
            at = change.lines.upperBound
        }
        if !changes.isEmpty { keep(at..<newLines.count, first: false, last: true) }
        self.rows = rows
        removed = changes.reduce(0) { $0 + $1.original.count }
        added = changes.reduce(0) { $0 + $1.lines.count }
    }

    /// `lines` with their part of the marks of all of them.
    private static func rows(_ kind: Row.Kind, _ lines: [String], _ marks: [Range<Int>]) -> [Row] {
        var start = 0, next = 0
        return lines.map { line in
            let range = start..<(start + line.utf16.count)
            var own: [Range<Int>] = []
            while next < marks.count, marks[next].upperBound <= range.lowerBound { next += 1 }
            var i = next
            while i < marks.count, marks[i].lowerBound < range.upperBound {
                let part = marks[i].clamped(to: range)
                if !part.isEmpty { own.append((part.lowerBound - start)..<(part.upperBound - start)) }
                i += 1
            }
            start = range.upperBound + 1
            return Row(kind: kind, text: line, marks: own)
        }
    }
}

/// The words that differ between two texts.
struct WordChanges: Equatable {
    private(set) var removed: [Range<Int>] = []
    private(set) var added: [Range<Int>] = []

    /// More words than this on a side are not compared.
    static let limit = 3_000
    /// With more than this part of the words new, it is another text (a
    /// translation), and marks say nothing.
    static let mostChanged = 0.7

    init(old: String, new: String) {
        guard !old.isEmpty, !new.isEmpty else { return }
        let a = Self.words(old), b = Self.words(new)
        guard a.count <= Self.limit, b.count <= Self.limit else { return }
        var gone = Set<Int>(), come = Set<Int>()
        for step in b.map(\.text).difference(from: a.map(\.text)) {
            switch step {
            case .remove(let i, _, _): gone.insert(i)
            case .insert(let i, _, _): come.insert(i)
            }
        }
        func share(_ words: [Word], _ changed: Set<Int>) -> Double {
            let real = words.indices.filter { words[$0].isWord }
            return real.isEmpty ? 0 : Double(real.filter(changed.contains).count) / Double(real.count)
        }
        guard max(share(a, gone), share(b, come)) <= Self.mostChanged else { return }
        removed = Self.ranges(a, gone)
        added = Self.ranges(b, come)
    }

    private struct Word {
        let text: Substring
        let range: Range<Int>
        let isWord: Bool
    }

    /// Letters and digits together, spaces together, and each other
    /// character alone.
    private static func words(_ text: String) -> [Word] {
        func kind(_ c: Character) -> Int { c.isLetter || c.isNumber ? 0 : c == "\n" ? 2 : c.isWhitespace ? 1 : 3 }
        var result: [Word] = [], start = text.startIndex, offset = 0
        while start < text.endIndex {
            let k = kind(text[start])
            var end = text.index(after: start)
            while k < 2, end < text.endIndex, kind(text[end]) == k { end = text.index(after: end) }
            let part = text[start..<end], length = part.utf16.count
            result.append(Word(text: part, range: offset..<(offset + length), isWord: k == 0))
            offset += length
            start = end
        }
        return result
    }

    /// Changed words next to each other are one mark.
    private static func ranges(_ words: [Word], _ changed: Set<Int>) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for i in words.indices where changed.contains(i) {
            if let last = result.last, last.upperBound == words[i].range.lowerBound {
                result[result.count - 1] = last.lowerBound..<words[i].range.upperBound
            } else {
                result.append(words[i].range)
            }
        }
        return result
    }
}
