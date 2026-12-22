import Foundation

// What Kiri puts on a PDF's pages, and what it has to know of the file
// before it does: the kinds of mark and their colors, where the corners of
// a marked line go, which files are left alone, and whether a file that was
// just written has the annotations it should. The app does the rest with
// PDFKit (`PDFFile`, `PDFMarking`).

/// A mark on a PDF's text.
public enum MarkKind: String, CaseIterable, Sendable {
    case highlight, underline, strikethrough

    /// Its name in the menus, the bar and Undo.
    public var name: String {
        switch self {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strikethrough: "Strikethrough"
        }
    }

    /// The annotation's subtype in the file (ISO 32000-1, 12.5.6.10).
    public var subtype: String {
        switch self {
        case .highlight: "Highlight"
        case .underline: "Underline"
        case .strikethrough: "StrikeOut"
        }
    }

    public init?(subtype: String) {
        guard let kind = Self.allCases.first(where: { $0.subtype == subtype }) else { return nil }
        self = kind
    }
}

/// The five colors of marks. They go into the file, on a page that is white
/// in every theme, so no theme changes them (docs/DESIGN.md §3.3).
public enum MarkColor: String, CaseIterable, Sendable {
    case yellow, green, blue, pink, purple

    public var name: String { rawValue.capitalized }

    /// 0xRRGGBB, for a mark of `kind`: pale over text, strong for a line.
    public func value(for kind: MarkKind) -> UInt32 { kind == .highlight ? mark.fill : mark.ink }

    var mark: Honey.Mark {
        switch self {
        case .yellow: Honey.markYellow
        case .green: Honey.markGreen
        case .blue: Honey.markBlue
        case .pink: Honey.markPink
        case .purple: Honey.markPurple
        }
    }

    /// The one of the five a color in a file is, if it is one of them.
    public init?(red: Double, green: Double, blue: Double) {
        func near(_ value: UInt32) -> Bool {
            let parts = [16, 8, 0].map { Double((value >> UInt32($0)) & 0xFF) / 255 }
            return zip(parts, [red, green, blue]).allSatisfy { abs($0 - $1) < 0.012 }
        }
        guard let color = Self.allCases.first(where: { [$0.mark.fill, $0.mark.ink, $0.mark.text].contains(where: near) }) else { return nil }
        self = color
    }
}

public extension Honey {
    /// A mark's color over text (`fill`, multiplied into the page; a note's
    /// too), as a line on it (`ink`), and of a text box's text (`text`).
    struct Mark: Sendable, Equatable {
        public let fill: UInt32
        public let ink: UInt32
        public let text: UInt32
    }

    static let markYellow = Mark(fill: 0xFFE066, ink: 0xB97700, text: 0x8F5700)
    static let markGreen = Mark(fill: 0xB9ECA8, ink: 0x2F8A43, text: 0x23713A)
    static let markBlue = Mark(fill: 0xAEDBFF, ink: 0x1F6FC4, text: 0x1A5FAA)
    static let markPink = Mark(fill: 0xFFC4DD, ink: 0xD0337A, text: 0xB02565)
    static let markPurple = Mark(fill: 0xDDCBFF, ink: 0x7B4FD0, text: 0x6A3FC0)
}

/// Where the corners of a marked line go in the file.
public enum MarkCorners {
    /// How a line of text lies on its page, before the page itself is
    /// turned: 0 is as text usually does, 90 with its lines going up, 180
    /// upside down, 270 going down. `first` and `last` are the middles of
    /// the line's first and last characters. `rotation` is the page's
    /// (clockwise): it is what tells a line that is upside down, so that it
    /// can be read on its page, from one in a script that goes from right to
    /// left; and what a single character goes by.
    public static func turn(from first: CGPoint, to last: CGPoint, rotation: Int) -> Int {
        let x = last.x - first.x, y = last.y - first.y
        let page = ((rotation % 360) + 360) % 360
        if abs(x) < 0.5, abs(y) < 0.5 { return page }
        if abs(y) > abs(x) { return y > 0 ? 90 : 270 }
        return x < 0 && page == 180 ? 180 : 0
    }

    /// The corners of `rect`, a line of text in the page's own space that
    /// lies as `turn` says, in the order annotations have them: the text's
    /// top left, top right, bottom left and bottom right. An underline is
    /// drawn along the last two.
    public static func points(_ rect: CGRect, turn: Int) -> [CGPoint] {
        let a = CGPoint(x: rect.minX, y: rect.minY), b = CGPoint(x: rect.maxX, y: rect.minY)
        let c = CGPoint(x: rect.maxX, y: rect.maxY), d = CGPoint(x: rect.minX, y: rect.maxY)
        switch turn {
        case 90: return [a, d, b, c]
        case 180: return [b, a, c, d]
        case 270: return [c, b, d, a]
        default: return [d, c, a, b]
        }
    }
}

/// Why a PDF can't be annotated in Kiri, when it can't.
public enum AnnotationLimit: String, CaseIterable, Sendable {
    /// Too large to be held in memory: its pages are read from the file
    /// itself, which must not change under them.
    case tooLarge
    /// Any change breaks a digital signature.
    case signed
    /// macOS may write it back without its password.
    case encrypted
    /// Its author doesn't allow it.
    case restricted

    /// The largest file that is read into memory, and so can be annotated.
    public static let largestInMemory = 256 << 20

    public static func limit(size: Int, encrypted: Bool, allowsCommenting: Bool, signed: Bool) -> AnnotationLimit? {
        if size > largestInMemory { return .tooLarge }
        if !allowsCommenting { return .restricted }
        if encrypted { return .encrypted }
        return signed ? .signed : nil
    }

    /// What the bar says.
    public var explanation: String {
        switch self {
        case .tooLarge: "This PDF is too large to annotate. Kiri can annotate files up to 256 MB."
        case .signed: "This PDF is signed, and any change would break the signature. You can annotate a copy, but it won’t have a valid signature."
        case .encrypted: "This PDF is protected with encryption, which could be lost if Kiri saved it."
        case .restricted: "The author of this PDF doesn’t allow annotations."
        }
    }

    /// A copy without what stands in the way is worth offering. (Not of a
    /// file someone protected.)
    public var offersCopy: Bool { self == .signed }
}

/// Digital signatures, as far as telling a signed file goes.
public enum PDFSignature {
    /// Whether a signature with this byte range (offset, length, offset,
    /// length) is still about the bytes of `file`: the hole between the two
    /// parts holds the signature itself, a string in angle brackets. A file
    /// written anew by an app that kept the field has it elsewhere, and
    /// nothing is left to break. A range that makes no sense counts as a
    /// signature: rather one file too many left alone.
    public static func covers(_ range: [Int], _ file: Data) -> Bool {
        guard range.count == 4, range.allSatisfy({ $0 >= 0 }) else { return true }
        let (from, fromOverflows) = range[0].addingReportingOverflow(range[1])
        guard !fromOverflows, from < range[2], range[2] <= file.count else { return false }
        let start = file.startIndex
        let blank: Set<UInt8> = [0, 9, 10, 12, 13, 32]
        let hole = file[(start + from)..<(start + range[2])]
        return hole.first { !blank.contains($0) } == UInt8(ascii: "<") && hole.last { !blank.contains($0) } == UInt8(ascii: ">")
    }
}

/// One annotation, as far as it is checked in a file that was just written.
public struct AnnotationPrint: Sendable, Equatable {
    public let subtype: String
    public let rect: CGRect
    /// Red, green and blue, 0 to 1; nil when it isn't known or isn't to be
    /// compared.
    public let color: [Double]?
    /// A note's or a text box's text, or the note on a mark.
    public let text: String
    /// A drawing's points, one line after the other, and its width; nil when
    /// they aren't to be compared.
    public let ink: Ink?

    public struct Ink: Sendable, Equatable {
        public let points: [CGPoint]
        public let width: Double

        public init(points: [CGPoint], width: Double) {
            self.points = points
            self.width = width
        }

        func matches(_ other: Ink) -> Bool {
            abs(width - other.width) < 0.02 && points.count == other.points.count
                && zip(points, other.points).allSatisfy { abs($0.x - $1.x) < 0.1 && abs($0.y - $1.y) < 0.1 }
        }
    }

    public init(subtype: String, rect: CGRect, color: [Double]? = nil, text: String? = nil, ink: Ink? = nil) {
        self.subtype = subtype
        self.rect = rect.standardized
        self.color = color
        self.ink = ink
        // (Files end lines in three ways, and macOS may write another.)
        self.text = (text ?? "").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
    }

    /// The same one, written and read again: places are rounded in a file,
    /// and an outline may be counted in or not.
    func matches(_ other: AnnotationPrint) -> Bool {
        guard subtype == other.subtype, text == other.text else { return false }
        let near = [(rect.minX, other.rect.minX), (rect.minY, other.rect.minY), (rect.maxX, other.rect.maxX), (rect.maxY, other.rect.maxY)]
            .allSatisfy { abs($0 - $1) <= 2 }
        guard near else { return false }
        if let ink, let theirs = other.ink, !ink.matches(theirs) { return false }
        guard let color, let theirs = other.color, color.count == theirs.count else { return true }
        return zip(color, theirs).allSatisfy { abs($0 - $1) < 0.02 }
    }

    /// The first page (0-based) whose annotations aren't the same ones in
    /// both, in any order; nil when all agree.
    public static func firstDifference(_ expected: [[AnnotationPrint]], _ written: [[AnnotationPrint]]) -> Int? {
        for page in 0..<max(expected.count, written.count) {
            guard page < expected.count, page < written.count, agree(expected[page], written[page]) else { return page }
        }
        return nil
    }

    public static func agree(_ expected: [AnnotationPrint], _ written: [AnnotationPrint]) -> Bool {
        guard expected.count == written.count else { return false }
        var left = written
        for one in expected {
            guard let i = left.firstIndex(where: one.matches) else { return false }
            left.remove(at: i)
        }
        return true
    }
}
