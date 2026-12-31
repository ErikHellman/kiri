import Foundation

/// A stretch of text that looks the same: what spans, which lie in one
/// another, come to.
public struct SyntaxRun: Equatable, Sendable {
    public var range: Range<Int>
    /// The kind that gives the color; nil for plain text.
    public var color: SyntaxKind?
    /// The kind that gives the typeface (bold, italic); nil for the plain one.
    public var face: SyntaxKind?
    /// The level of the heading that it is in, for its size; 0 for other text.
    public var level: Int

    public init(_ range: Range<Int>, color: SyntaxKind? = nil, face: SyntaxKind? = nil, level: Int = 0) {
        self.range = range
        self.color = color
        self.face = face
        self.level = level
    }

    /// How much larger than other text a heading of `level` is.
    public static func scale(ofLevel level: Int) -> Double {
        switch level {
        case 1: 1.5
        case 2: 1.3
        case 3: 1.15
        default: 1
        }
    }

    /// The runs that `spans` (the innermost last) make of all of `range`,
    /// one after the other. A color comes from the innermost span; the
    /// typeface from the innermost that has one, so code in a heading is as
    /// bold as the heading.
    public static func runs(of spans: [SyntaxSpan], headings: [HeadingSpan] = [], in range: Range<Int>) -> [SyntaxRun] {
        guard !range.isEmpty else { return [] }
        let kinds = SyntaxKind.allCases
        let numbers = Dictionary(uniqueKeysWithValues: zip(kinds, UInt8(1)...))
        var colors = [UInt8](repeating: 0, count: range.count), faces = colors, levels = colors
        for heading in headings where scale(ofLevel: heading.level) != 1 {
            for i in heading.range.clamped(to: range) { levels[i - range.lowerBound] = UInt8(heading.level) }
        }
        for span in spans {
            let r = span.range.clamped(to: range)
            guard !r.isEmpty, let number = numbers[span.kind] else { continue }
            for i in r.lowerBound - range.lowerBound..<r.upperBound - range.lowerBound {
                colors[i] = number
                if span.isMark { faces[i] = 0 } else if span.kind.hasFace { faces[i] = number }
            }
        }
        func kind(_ number: UInt8) -> SyntaxKind? { number == 0 ? nil : kinds[Int(number) - 1] }
        var runs: [SyntaxRun] = [], start = 0
        for i in 1...range.count where i == range.count || colors[i] != colors[start] || faces[i] != faces[start]
            || levels[i] != levels[start] {
            runs.append(SyntaxRun(range.lowerBound + start..<range.lowerBound + i, color: kind(colors[start]), face: kind(faces[start]),
                                  level: Int(levels[start])))
            start = i
        }
        return runs
    }
}

extension SyntaxKind {
    /// Whether text of this kind has a typeface of its own (bold or italic).
    public var hasFace: Bool { self == .heading || self == .strong || self == .emphasis }
}

extension IndexSet {
    /// The same characters after `old` was replaced by `newLength` units:
    /// what is behind the edit moves along, and what was edited is not in it.
    public mutating func follow(old: Range<Int>, newLength: Int) {
        remove(integersIn: old)
        let change = newLength - old.count
        if change != 0 { shift(startingAt: old.upperBound, by: change) }
    }
}
