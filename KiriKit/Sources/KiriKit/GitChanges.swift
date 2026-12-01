import Foundation

/// A run of lines that differ between a file's last commit and its text
/// now: lines added, lines changed, or lines deleted from between two.
public struct GitChange: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case added, modified, deleted
    }

    public let kind: Kind
    /// The lines of the text now (0-based, as `LineIndex` counts them).
    /// Empty for a deletion: the lines were deleted from before `lines.lowerBound`.
    public let lines: Range<Int>
    /// The lines of the committed text they replace; empty for an addition.
    public let original: Range<Int>

    public init(lines: Range<Int>, original: Range<Int>) {
        self.lines = lines
        self.original = original
        kind = lines.isEmpty ? .deleted : original.isEmpty ? .added : .modified
    }

    /// The line a change shows on in the gutter: its first, or for a
    /// deletion the line above the gap (the first line when the deletion
    /// is at the top).
    public var anchorLine: Int { kind == .deleted ? max(lines.lowerBound - 1, 0) : lines.lowerBound }
    /// Its last line in the gutter.
    public var lastLine: Int { kind == .deleted ? anchorLine : lines.upperBound - 1 }

    /// Whether it shows on `line` in the gutter.
    public func shows(onLine line: Int) -> Bool { line >= anchorLine && line <= lastLine }
}

/// How a file's text differs from its last commit, line by line: what the
/// gutter marks and a change's peek shows (and reverts to). The text is
/// split at "\n", as `LineIndex` splits it, so a text that ends in a
/// newline has an empty last line on both sides.
public struct GitChanges: Equatable, Sendable {
    /// The committed text's lines.
    public let originalLines: [String]
    /// In the order of the text, none touching another.
    public let changes: [GitChange]
    /// How many lines the text had.
    public let lineCount: Int

    /// Past this many lines left to compare, after the lines both ends have
    /// in common, it is all one change: comparing two big, different texts
    /// line by line takes long, and says little more.
    public static let compareLimit = 8_000

    /// How `text` differs from `original` (both with "\n" line endings).
    public init(original: String, text: String) {
        self.init(originalLines: Self.lines(of: original), lines: Self.lines(of: text))
    }

    public init(originalLines old: [String], lines new: [String]) {
        originalLines = old
        lineCount = new.count
        // The lines both have at the start and at the end are the same.
        var head = 0
        while head < old.count, head < new.count, old[head] == new[head] { head += 1 }
        var tail = 0
        while tail < old.count - head, tail < new.count - head, old[old.count - 1 - tail] == new[new.count - 1 - tail] {
            tail += 1
        }
        let oldMiddle = old[head..<(old.count - tail)]
        let newMiddle = new[head..<(new.count - tail)]
        if oldMiddle.isEmpty, newMiddle.isEmpty {
            changes = []
        } else if oldMiddle.isEmpty || newMiddle.isEmpty || oldMiddle.count + newMiddle.count > Self.compareLimit {
            changes = [GitChange(lines: newMiddle.indices, original: oldMiddle.indices)]
        } else {
            changes = Self.hunks(Array(oldMiddle), Array(newMiddle), offset: head)
        }
    }

    /// Changes from line by line differences: the lines removed and added
    /// next to each other are one change.
    private static func hunks(_ old: [String], _ new: [String], offset: Int) -> [GitChange] {
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for step in difference {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [GitChange] = []
        var i = 0, j = 0
        while i < old.count || j < new.count {
            guard removed.contains(i) || inserted.contains(j) else {
                i += 1
                j += 1
                continue
            }
            let (oldStart, newStart) = (i, j)
            while removed.contains(i) || inserted.contains(j) {
                while removed.contains(i) { i += 1 }
                while inserted.contains(j) { j += 1 }
            }
            result.append(GitChange(lines: (newStart + offset)..<(j + offset), original: (oldStart + offset)..<(i + offset)))
        }
        return result
    }

    /// A text's lines, as `LineIndex` counts them: split at each "\n"
    /// alone (as code units, which is also quicker than by characters, and
    /// keeps a "\r" before it).
    public static func lines(of text: String) -> [String] {
        text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    public var isEmpty: Bool { changes.isEmpty }

    /// The change that shows on `line` in the gutter.
    public func change(onLine line: Int) -> GitChange? {
        // (A deletion shares its line with the line's own change, if it has one: that one first.)
        changes.first { $0.kind != .deleted && $0.shows(onLine: line) } ?? changes.first { $0.shows(onLine: line) }
    }

    /// The first change below `line`, or the first of all past the last.
    public func change(after line: Int) -> GitChange? {
        changes.first { $0.anchorLine > line } ?? changes.first
    }

    /// The last change above `line`, or the last of all before the first.
    public func change(before line: Int) -> GitChange? {
        changes.last { $0.anchorLine < line } ?? changes.last
    }

    /// The committed text of `change`.
    public func originalText(of change: GitChange) -> [String] { Array(originalLines[change.original]) }

    /// What to replace in the text now (UTF-16 offsets, as `lineIndex`
    /// has them) to put `change` back as it was committed.
    public func revert(_ change: GitChange, in lineIndex: LineIndex) -> (range: Range<Int>, text: String) {
        let old = originalText(of: change)
        let (first, end) = (change.lines.lowerBound, change.lines.upperBound)
        let count = lineIndex.lineCount
        if end < count {
            // Whole lines with their newlines, up to the line after.
            return (lineIndex.starts[first]..<lineIndex.starts[end], old.map { $0 + "\n" }.joined())
        }
        // To the end of the text, which has no newline after its last line:
        // the newline before the change goes or stays with it.
        guard first > 0 else { return (0..<lineIndex.length, old.joined(separator: "\n")) }
        let start = first < count ? lineIndex.starts[first] - 1 : lineIndex.length
        return (start..<lineIndex.length, old.isEmpty ? "" : "\n" + old.joined(separator: "\n"))
    }
}
