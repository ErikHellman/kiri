import Foundation

/// How many characters (as a person counts them: an emoji is one) a part of
/// an editor's text has. For the column of the caret, which is counted at
/// every move of it.
public enum CharacterCount {
    /// The characters of `text` in the UTF-16 `range`.
    ///
    /// The text of an editor is an `NSString`, and to walk its characters
    /// one by one takes long on a line of some megabytes (a minified file,
    /// a JSON file on one line): about 0.4 s for 5,000,000 units on an M4 Pro,
    /// at every move of the caret. So the units are read in pieces.
    /// ASCII needs no more than that; from the first other unit on, a copy
    /// as a native string is counted.
    public static func characters(of text: NSString, in range: Range<Int>) -> Int {
        guard !range.isEmpty else { return 0 }
        var at = range.lowerBound
        var isASCII = true
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(range.count, 1 << 16)) { piece in
            guard let units = piece.baseAddress else { return }
            while at < range.upperBound {
                let count = min(piece.count, range.upperBound - at)
                text.getCharacters(units, range: NSRange(location: at, length: count))
                // A return may be one character with the line feed after it.
                if let other = piece[..<count].firstIndex(where: { $0 >= 0x80 || $0 == 0x0D }) {
                    at += other
                    isASCII = false
                    return
                }
                at += count
            }
        }
        if isASCII { return range.count }
        // The unit before may be one character with what follows (an accent
        // of its own after a letter), so the rest starts with it.
        let start = max(at - 1, range.lowerBound)
        let rest = [unichar](unsafeUninitializedCapacity: range.upperBound - start) { units, count in
            count = range.upperBound - start
            guard let base = units.baseAddress else { return }
            text.getCharacters(base, range: NSRange(location: start, length: count))
        }
        return start - range.lowerBound + String(decoding: rest, as: UTF16.self).count
    }
}
