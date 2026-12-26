import Foundation

/// How wide lines are in a font whose letters all have one width.
public enum LineWidth {
    /// The width of the widest line in `range` of `text` (UTF-16 units; it
    /// starts where a line starts). Never less than what is drawn: a letter
    /// that a font may have to borrow from another font, and that is wider
    /// there (Chinese, an emoji), counts as two or three.
    /// - Parameters:
    ///   - letter: the width of a letter.
    ///   - tabStop: the distance between two tab stops.
    public static func widest(in text: NSString, range: Range<Int>, letter: Double, tabStop: Double) -> Double {
        var widest = 0.0, width = 0.0, at = range.lowerBound
        withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(max(range.count, 1), 1 << 16)) { piece in
            guard let characters = piece.baseAddress else { return }
            while at < range.upperBound {
                let count = min(piece.count, range.upperBound - at)
                text.getCharacters(characters, range: NSRange(location: at, length: count))
                for i in 0..<count {
                    switch characters[i] {
                    case 0x0A:
                        widest = max(widest, width)
                        width = 0
                    case 0x09: width = tabStop > 0 ? ((width / tabStop).rounded(.down) + 1) * tabStop : width + letter
                    case 0..<0x0590, 0x2500..<0x25A0, 0xDC00..<0xE000: width += letter
                    default: width += 2 * letter
                    }
                }
                at += count
            }
        }
        return max(widest, width)
    }
}
