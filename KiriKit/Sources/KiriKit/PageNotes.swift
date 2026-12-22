import Foundation

// Notes and text boxes on a PDF's pages, as far as it is arithmetic and
// text: the tools, how a text box says its font in the file, whether a text
// has formatting that would be lost, where things are on a page that is
// turned or cropped, and where a note's card goes. The app does the rest
// with PDFKit (`PDFNotes`, `PDFWriting`).

/// What the annotation bar's tools put on a page.
public enum AnnotationTool: String, CaseIterable, Sendable {
    case highlight, underline, strikethrough, pen, note, text

    /// The mark on text that it makes, if it is one.
    public var mark: MarkKind? { MarkKind(rawValue: rawValue) }

    /// What it makes, as an edit is called: "Delete Drawing".
    public var item: String { self == .pen ? "Drawing" : name }

    /// It puts one thing where the next click is, and is off again.
    public var isForOne: Bool { self == .note || self == .text }

    public init(_ kind: MarkKind) {
        self = switch kind {
        case .highlight: .highlight
        case .underline: .underline
        case .strikethrough: .strikethrough
        }
    }

    /// Its name in the menus, the bar and Undo.
    public var name: String {
        switch self {
        case .note: "Note"
        case .text: "Text Box"
        case .pen: "Pen"
        default: mark?.name ?? ""
        }
    }
}

public extension MarkColor {
    /// 0xRRGGBB of what a tool makes: pale over text and for a note, strong
    /// for a line, darker for text that is to be read.
    func value(with tool: AnnotationTool) -> UInt32 {
        switch tool {
        case .note: value(for: .highlight)
        case .text: mark.text
        case .pen: mark.ink
        default: value(for: tool.mark ?? .highlight)
        }
    }

    /// Its red, green and blue, 0 to 1.
    func parts(with tool: AnnotationTool) -> [Double] {
        let value = value(with: tool)
        return [16, 8, 0].map { Double((value >> UInt32($0)) & 0xFF) / 255 }
    }
}

/// How the text of a text box looks: one font, one size, one color.
public struct TextBoxStyle: Sendable, Equatable {
    /// A PostScript name.
    public var font: String
    public var size: Double
    /// Red, green and blue, 0 to 1.
    public var color: [Double]

    public static let plainFont = "Helvetica"
    /// The sizes the bar has, in points.
    public static let sizes: [Double] = [10, 12, 14, 18, 24, 36]
    public static let usualSize = 14.0

    public init(font: String = TextBoxStyle.plainFont, size: Double = TextBoxStyle.usualSize, color: [Double]) {
        self.font = font
        self.size = size
        self.color = color
    }

    /// As the file says it (ISO 32000-1, 12.7.3.3). The color goes first:
    /// macOS writes a string that begins with a slash as a name, which other
    /// apps, and macOS itself, can't read again.
    public var appearance: String {
        let parts = color.map { Self.number($0, places: 3) }.joined(separator: " ")
        return "\(parts) rg /\(font) \(Self.number(size, places: 2)) Tf"
    }

    private static func number(_ value: Double, places: Int) -> String {
        var text = String(format: "%.\(places)f", locale: Locale(identifier: "en_US_POSIX"), value)
        while text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }

    /// From what a file says, by any app; nil when it names no font size.
    public init?(appearance: String) {
        var numbers: [Double] = []
        var name: String?, size: Double?, color = [0.0, 0.0, 0.0]
        for word in appearance.split(whereSeparator: \.isWhitespace) {
            if word.hasPrefix("/") {
                name = String(word.dropFirst())
            } else if let number = Double(word) {
                numbers.append(number)
            } else {
                switch word {
                case "Tf": size = numbers.last
                case "g" where numbers.count >= 1: color = Array(repeating: numbers[numbers.count - 1], count: 3)
                case "rg" where numbers.count >= 3: color = Array(numbers.suffix(3))
                case "k" where numbers.count >= 4:
                    let ink = Array(numbers.suffix(4))
                    color = ink.prefix(3).map { (1 - $0) * (1 - ink[3]) }
                default: break
                }
                numbers = []
            }
        }
        // (0: as large as fits, which only the app that made it knows.)
        guard let size, size > 0 else { return nil }
        self.init(font: Self.postScriptName(name ?? ""), size: size, color: color.map { min(1, max(0, $0)) })
    }

    /// The short names form fields and text boxes go by.
    private static func postScriptName(_ name: String) -> String {
        switch name {
        case "Helv", "": plainFont
        case "HeBo": "Helvetica-Bold"
        case "HeOb": "Helvetica-Oblique"
        case "TiRo": "Times-Roman"
        case "TiBo": "Times-Bold"
        case "TiIt": "Times-Italic"
        case "Cour": "Courier"
        case "CoBo": "Courier-Bold"
        case "CoOb": "Courier-Oblique"
        default: name
        }
    }
}

/// The formatted text some apps keep beside an annotation's plain text (its
/// `RC`, a little XHTML).
public enum AnnotationRichText {
    /// It has no more to it than the plain text, in one look: changing the
    /// text loses nothing. Anything with a part of its own look counts as
    /// formatted, and so does what can't be made out.
    public static func isPlain(_ xhtml: String) -> Bool {
        var parts = 0
        var rest = xhtml[...]
        while let open = rest.firstIndex(of: "<") {
            guard let close = rest[open...].firstIndex(of: ">") else { return false }
            let tag = rest[rest.index(after: open)..<close]
            rest = rest[rest.index(after: close)...]
            guard let first = tag.first, first != "/", first != "?", first != "!" else { continue }
            let name = tag.prefix { !$0.isWhitespace && $0 != "/" }.lowercased()
            switch name {
            case "body", "p", "br", "html", "div": continue
            // Many write even the plainest text as one span.
            case "span": parts += 1
            default: return false
            }
            if parts > 1 { return false }
        }
        // One span with text beside it is a part with another look.
        guard parts == 1 else { return true }
        let spans = xhtml.components(separatedBy: "<span")
        let outside = [spans[0], spans[1].components(separatedBy: "</span>").dropFirst().joined()].joined()
        return text(of: outside).allSatisfy(\.isWhitespace)
    }

    private static func text(of xhtml: String) -> String {
        var inTag = false
        return String(xhtml.filter { character in
            if character == "<" { inTag = true }
            defer { if character == ">" { inTag = false } }
            return !inTag
        })
    }
}

/// A page as it shows: cropped, and turned by a quarter or more. Places on
/// it (`shown`) are from the bottom left corner of what shows, upright, with
/// y going up; an annotation's are the page's own.
public struct TurnedPage: Sendable, Equatable {
    /// What shows of the page, in its own space.
    public let box: CGRect
    /// Clockwise: 0, 90, 180 or 270.
    public let rotation: Int

    public init(box: CGRect, rotation: Int) {
        self.box = box.standardized
        self.rotation = ((rotation % 360) + 360) % 360
    }

    public var size: CGSize {
        rotation % 180 == 0 ? box.size : CGSize(width: box.height, height: box.width)
    }

    public func shown(_ point: CGPoint) -> CGPoint {
        let x = point.x - box.minX, y = point.y - box.minY
        switch rotation {
        case 90: return CGPoint(x: y, y: box.width - x)
        case 180: return CGPoint(x: box.width - x, y: box.height - y)
        case 270: return CGPoint(x: box.height - y, y: x)
        default: return CGPoint(x: x, y: y)
        }
    }

    public func page(_ point: CGPoint) -> CGPoint {
        let x: CGFloat, y: CGFloat
        switch rotation {
        case 90: (x, y) = (box.width - point.y, point.x)
        case 180: (x, y) = (box.width - point.x, box.height - point.y)
        case 270: (x, y) = (point.y, box.height - point.x)
        default: (x, y) = (point.x, point.y)
        }
        return CGPoint(x: x + box.minX, y: y + box.minY)
    }

    public func shown(_ rect: CGRect) -> CGRect { Self.rect(shown(rect.origin), shown(CGPoint(x: rect.maxX, y: rect.maxY))) }
    public func page(_ rect: CGRect) -> CGRect { Self.rect(page(rect.origin), page(CGPoint(x: rect.maxX, y: rect.maxY))) }

    private static func rect(_ a: CGPoint, _ b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// `rect` (as shown) moved so that all of it is on what shows of the
    /// page; from the top left when it is larger.
    public func kept(_ rect: CGRect) -> CGRect {
        var kept = rect
        kept.origin.x = max(0, min(rect.minX, size.width - rect.width))
        kept.origin.y = min(size.height - rect.height, max(0, rect.minY))
        return kept
    }
}

/// How wide and high text boxes are.
public enum TextBoxPlace {
    /// Of a box made with a click.
    public static let usualWidth = 220.0
    public static let leastWidth = 40.0
    /// Around the text, on each side.
    public static let padding = 3.0

    /// A new box's top left corner and width, as shown on the page, for a
    /// click at `from`, or a drag from there to `to`. After a click, the
    /// first line is where the click was, and the box ends at the page's edge.
    public static func new(from: CGPoint, to: CGPoint, lineHeight: Double, on page: TurnedPage) -> (corner: CGPoint, width: Double) {
        let dragged = abs(to.x - from.x) >= 8
        let room = Double(page.size.width)
        if dragged {
            let left = max(0, Double(min(from.x, to.x)))
            let width = min(room - left, max(leastWidth, Double(abs(to.x - from.x))))
            return (CGPoint(x: min(left, room - width), y: Double(max(from.y, to.y))), width)
        }
        // (Near the right edge it starts further left, or no word would fit.)
        let left = max(0, min(Double(from.x) - padding, room - leastWidth * 2))
        return (CGPoint(x: left, y: Double(from.y) + lineHeight / 2 + padding), min(usualWidth, room - left))
    }

    /// Its frame (as shown) at another height: it grows down from its top,
    /// and up from the page's bottom edge.
    public static func frame(corner: CGPoint, width: Double, height: Double, on page: TurnedPage) -> CGRect {
        page.kept(CGRect(x: Double(corner.x), y: Double(corner.y) - height, width: width, height: height))
    }

    /// Its frame with one side pulled to `x`.
    public static func pulled(_ frame: CGRect, leftSide: Bool, to x: Double, on page: TurnedPage) -> CGRect {
        let x = min(max(0, x), Double(page.size.width))
        let least = min(leastWidth, Double(frame.width))
        if leftSide {
            let left = min(x, Double(frame.maxX) - least)
            return CGRect(x: left, y: Double(frame.minY), width: Double(frame.maxX) - left, height: Double(frame.height))
        }
        return CGRect(x: Double(frame.minX), y: Double(frame.minY), width: max(least, x - Double(frame.minX)), height: Double(frame.height))
    }
}

/// Where a note's card goes in the panel: beside what it belongs to.
public enum NoteCardPlace {
    public static let gap = 8.0

    /// The card's top left corner (y goes down): right of `anchor`, or left
    /// of it when there is no room, its top at the anchor's; always inside
    /// `room`.
    public static func origin(size: CGSize, beside anchor: CGRect, in room: CGRect) -> CGPoint {
        var x = anchor.maxX + gap
        if x + size.width > room.maxX {
            let left = anchor.minX - gap - size.width
            x = left >= room.minX ? left : room.maxX - size.width
        }
        // With no room on either side it is over the page: below what it
        // belongs to, or above it, so that still shows.
        var y = anchor.minY
        if x < anchor.maxX, x + size.width > anchor.minX {
            y = anchor.maxY + gap + size.height <= room.maxY ? anchor.maxY + gap : anchor.minY - gap - size.height
        }
        return CGPoint(x: max(room.minX, min(x, room.maxX - size.width)), y: max(room.minY, min(y, room.maxY - size.height)))
    }
}
