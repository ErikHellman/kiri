import Foundation

// What the status bar says about the caret, and how much room it keeps for
// it. Plain Foundation so it tests on Linux.

/// The status bar's position item.
public enum StatusText {
    /// "Ln 12, Col 5", or with a selection its length in the column's
    /// place: "Ln 12, Sel 5".
    public static func position(line: Int, column: Int, selected: Int = 0) -> String {
        selected > 0 ? "Ln \(line), Sel \(selected)" : "Ln \(line), Col \(column)"
    }

    /// The same for VoiceOver: "Line 12 of 340, column 5" or
    /// "Line 12 of 340, 5 characters selected".
    public static func spokenPosition(line: Int, lineCount: Int, column: Int, selected: Int = 0) -> String {
        let place = "Line \(line) of \(lineCount)"
        if selected > 0 { return "\(place), \(selected) character\(selected == 1 ? "" : "s") selected" }
        return "\(place), column \(column)"
    }

    /// The multi-line editing item: "Multi-line · 4 lines".
    public static func multiLine(lines: Int) -> String { "Multi-line · \(lines) line\(lines == 1 ? "" : "s")" }

    /// The same for VoiceOver.
    public static func spokenMultiLine(lines: Int) -> String {
        "Multi-line editing, carets on \(lines) line\(lines == 1 ? "" : "s")"
    }

    /// The room the position item keeps, so the bar doesn't change width as
    /// the caret moves: as many digits as the document's last line, its
    /// longest line and its whole length can need. It changes only when one
    /// of those passes a power of ten.
    public struct Reserve: Equatable, Sendable {
        public let lineDigits: Int
        public let columnDigits: Int
        public let selectionDigits: Int

        /// - Parameters:
        ///   - lineCount: the document's lines.
        ///   - longestLine: the length of its longest line (the caret can
        ///     stand one past it).
        ///   - length: the length of the whole text, the most a selection holds.
        public init(lineCount: Int = 1, longestLine: Int = 0, length: Int = 0) {
            // A new document doesn't grow the bar at its tenth line or
            // column, or its hundredth character.
            lineDigits = max(2, Self.digits(lineCount))
            columnDigits = max(2, Self.digits(longestLine + 1))
            selectionDigits = max(3, Self.digits(length))
        }

        /// The widest texts the document can show, for laying out in
        /// tabular digits (every digit as wide as 8).
        public var texts: [String] {
            func eights(_ n: Int) -> String { String(repeating: "8", count: n) }
            return ["Ln \(eights(lineDigits)), Col \(eights(columnDigits))",
                    "Ln \(eights(lineDigits)), Sel \(eights(selectionDigits))"]
        }

        static func digits(_ n: Int) -> Int { String(max(n, 0)).count }
    }
}
