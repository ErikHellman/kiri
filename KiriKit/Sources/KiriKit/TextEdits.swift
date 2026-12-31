import Foundation

/// One replacement in a text: the UTF-16 `range` of it goes, `text` comes.
public struct TextEdit: Equatable, Sendable {
    public var range: Range<Int>
    public var text: String

    public init(_ range: Range<Int>, _ text: String) {
        self.range = range
        self.text = text
    }

    /// How much longer the text gets.
    var delta: Int { text.utf16.count - range.count }
}

/// Replacements made together, as one step: what one key does at every
/// caret (`MultiCaret`). Their ranges are all of the text before any of
/// them is made, go down the text and don't overlap.
public struct TextEdits: Equatable, Sendable {
    public private(set) var edits: [TextEdit]

    public init(_ edits: [TextEdit]) {
        assert(zip(edits, edits.dropFirst()).allSatisfy { $0.range.upperBound <= $1.range.lowerBound }, "edits out of order")
        self.edits = edits
    }

    /// What puts `text` back after these edits were made in it.
    public func inverse(in text: NSString) -> TextEdits {
        var delta = 0
        return TextEdits(edits.map { edit in
            let start = edit.range.lowerBound + delta
            delta += edit.delta
            return TextEdit(start..<(start + edit.text.utf16.count), text.substring(with: NSRange(edit.range)))
        })
    }

    /// The text with the edits made.
    public func applied(to text: NSString) -> String {
        let out = NSMutableString(string: String(text))
        for edit in edits.reversed() { out.replaceCharacters(in: NSRange(edit.range), with: edit.text) }
        return String(out)
    }

    /// One edit that does the same in `text`, from the first to the last of
    /// them; nil for none.
    public func joined(in text: NSString) -> TextEdit? {
        guard let first = edits.first, let last = edits.last else { return nil }
        let range = first.range.lowerBound..<last.range.upperBound
        let there = TextEdits(edits.map { TextEdit(($0.range.lowerBound - range.lowerBound)..<($0.range.upperBound - range.lowerBound), $0.text) })
        return TextEdit(range, there.applied(to: text.substring(with: NSRange(range)) as NSString))
    }

    /// Where `offset` is once the edits are made. Inside a range that was
    /// replaced it goes to the end of what replaced it; right where
    /// something is put in it goes after it, or with `stays` not.
    func moved(_ offset: Int, stays: Bool = false) -> Int {
        var delta = 0
        for edit in edits {
            if edit.range.lowerBound > offset { break }
            if edit.range.isEmpty, edit.range.lowerBound == offset, stays { break }
            if edit.range.upperBound > offset { return edit.range.lowerBound + delta + edit.text.utf16.count }
            delta += edit.delta
        }
        return offset + delta
    }

    /// These edits undo one step of typing (or of deleting), and `next`,
    /// made after it in `text`, went on where it left off at every caret:
    /// they become what undoes both. False, with nothing changed, when
    /// `next` is something else.
    public mutating func absorb(_ next: TextEdits, in text: NSString) -> Bool {
        guard next.edits.count == edits.count else { return false }
        var out: [TextEdit] = []
        var delta = 0
        for (undo, edit) in zip(edits, next.edits) {
            let removed = text.substring(with: NSRange(edit.range))
            if edit.range.isEmpty, edit.range.lowerBound == undo.range.upperBound {
                // Typed on.
                out.append(TextEdit((undo.range.lowerBound + delta)..<(undo.range.upperBound + delta + edit.text.utf16.count), undo.text))
            } else if undo.range.isEmpty, edit.text.isEmpty, edit.range.upperBound == undo.range.lowerBound {
                // Deleted on, backward.
                let at = edit.range.lowerBound + delta
                out.append(TextEdit(at..<at, removed + undo.text))
            } else if undo.range.isEmpty, edit.text.isEmpty, edit.range.lowerBound == undo.range.lowerBound {
                // Deleted on, forward.
                let at = edit.range.lowerBound + delta
                out.append(TextEdit(at..<at, undo.text + removed))
            } else {
                return false
            }
            delta += edit.delta
        }
        edits = out
        return true
    }
}
