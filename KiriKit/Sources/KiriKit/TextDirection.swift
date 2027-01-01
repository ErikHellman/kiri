import Foundation

/// The side that the lines of a text start from (View ▸ Text Direction).
/// Chosen for each file, and kept with it (`FilePosition.direction`).
public enum TextDirection: String, CaseIterable, Sendable {
    case automatic, leftToRight, rightToLeft

    /// How the lines of a text in `language` run. By itself, prose follows
    /// its letters. Code and data are left to right: their brackets, keys and
    /// columns are, also where a line starts with a Hebrew comment or key.
    public func lines(in language: Language) -> LineDirection {
        switch self {
        case .automatic: language.isProse ? .byFirstLetter : .leftToRight
        case .leftToRight: .leftToRight
        case .rightToLeft: .rightToLeft
        }
    }

    /// Whether the first letter of `line` is of a script that is written
    /// from right to left. Nil without a letter: digits, punctuation and
    /// marks say nothing. The invisible marks that stand for a letter of
    /// one direction (RLM, LRM, ALM) count as one.
    public static func isRightToLeft(_ line: some StringProtocol) -> Bool? {
        for scalar in line.unicodeScalars {
            switch scalar.value {
            // (Most of a text: no look at the tables of Unicode.)
            case 0x41...0x5A, 0x61...0x7A, 0x200E: return false
            case 0..<0x80: continue
            case 0x200F, 0x061C: return true
            default: if scalar.properties.generalCategory.isLetter { return isRightToLeft(letter: scalar.value) }
            }
        }
        return nil
    }

    /// Whether `text` has anything of the blocks from Hebrew to Arabic
    /// Extended-A, where Hebrew, Arabic, Persian and Urdu are, or of the
    /// presentation forms. It is asked of each text that opens.
    public static func usesHebrewOrArabic(_ text: String) -> Bool {
        #if canImport(Darwin)
        let units = text as NSString
        #else
        let units = NSString(string: text)
        #endif
        // In pieces, as `LineIndex` reads a text: the one of an editor is an
        // NSString, and a copy of it as UTF-8 takes far longer.
        return withUnsafeTemporaryAllocation(of: unichar.self, capacity: min(max(units.length, 1), 1 << 14)) { piece in
            guard let characters = piece.baseAddress else { return false }
            var at = 0
            while at < units.length {
                let count = min(piece.count, units.length - at)
                units.getCharacters(characters, range: NSRange(location: at, length: count))
                // (No way out of this loop: so it takes many characters at once.)
                var found: UInt16 = 0
                for i in 0..<count {
                    let unit = characters[i]
                    found |= (unit &- 0x0590 < 0x0370 ? 1 : 0) | (unit &- 0xFB1D < 0x02E3 ? 1 : 0) | (unit &- 0xFE70 < 0x008F ? 1 : 0)
                }
                if found != 0 { return true }
                at += count
            }
            return false
        }
    }

    /// The blocks that Unicode gives to scripts of the classes R and AL:
    /// Hebrew to Arabic Extended-A, the presentation forms of both, and the
    /// two ranges of old and new scripts past the first plane.
    private static func isRightToLeft(letter: UInt32) -> Bool {
        switch letter {
        case 0x0590..<0x0900, 0xFB1D..<0xFE00, 0xFE70..<0xFF00, 0x10800..<0x11000, 0x1E800..<0x1F000: true
        default: false
        }
    }
}

/// How the lines of a text run (`TextDirection.lines`).
public enum LineDirection: Sendable {
    /// Each line as its own first letter says; left to right without one.
    case byFirstLetter
    case leftToRight, rightToLeft

    public func isRightToLeft(_ line: some StringProtocol) -> Bool {
        switch self {
        case .byFirstLetter: TextDirection.isRightToLeft(line) ?? false
        case .leftToRight: false
        case .rightToLeft: true
        }
    }
}

extension Language {
    /// A text that people read as sentences, not code or data.
    public var isProse: Bool { self == .plainText || self == .markdown }
}

private extension Unicode.GeneralCategory {
    var isLetter: Bool {
        switch self {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }
}
