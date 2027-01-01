import AppKit
import KiriKit

/// The look of the editor's text, besides its font and its colors: how its
/// lines run (`TextDirection`), and what follows from that.
struct EditorLook: Equatable {
    var lines = LineDirection.byFirstLetter
    /// Lines that don't wrap start at the left edge, also those from right to
    /// left among others: the right end of the text can be far out of sight.
    var keepsLeft = false
    /// Hebrew and Arabic letters are the system font's (`EditorFont.withSystemLetters`):
    /// in prose that has any. (To find their fonts takes longer than to open
    /// a file without them.)
    var systemLetters = false

    init() {}

    init(lines: LineDirection, wraps: Bool, systemLetters: Bool) {
        self.lines = lines
        keepsLeft = lines == .byFirstLetter && !wraps
        self.systemLetters = systemLetters
    }

    var paragraph: NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineHeightMultiple = 1.18
        style.baseWritingDirection = switch lines {
        case .byFirstLetter: .natural
        case .leftToRight: .leftToRight
        case .rightToLeft: .rightToLeft
        }
        // (The letters of a line run as its direction says all the same.)
        if keepsLeft { style.alignment = .left }
        return style
    }
}

extension TextDirection {
    /// In View ▸ Text Direction.
    var label: String {
        switch self {
        case .automatic: "Automatic"
        case .leftToRight: "Left to Right"
        case .rightToLeft: "Right to Left"
        }
    }
}

extension EditorController {
    /// Whether the line at `offset` runs from right to left. (A line can be
    /// all of a large file: the first letter is near its start.)
    func isRightToLeft(at offset: Int) -> Bool {
        guard look.lines == .byFirstLetter, let text = textView?.textStorage?.mutableString else { return look.lines == .rightToLeft }
        let index = currentLineIndex, line = index.range(ofLine: index.line(at: offset))
        return look.lines.isRightToLeft(text.substring(with: NSRange(location: line.lowerBound, length: min(line.count, 1000))))
    }
}

extension KiriTextView {
    /// The left and the right end of the last visual line of the line that
    /// ends at `offset`.
    func visualLine(endingAt offset: Int) -> (left: CGFloat, right: CGFloat)? {
        guard let tlm = textLayoutManager, let visible = visibleCharacters(),
              let place = tlm.location(visible.start, offsetBy: offset - visible.range.lowerBound),
              // (Nothing is laid out at the end of the text, only before it.)
              let fragment = tlm.textLayoutFragment(for: place)
                ?? tlm.location(place, offsetBy: -1).flatMap(tlm.textLayoutFragment(for:)) else { return nil }
        // (The empty line after a final newline has no characters.)
        guard let last = fragment.textLineFragments.last(where: { $0.characterRange.length > 0 }) else { return nil }
        let left = textContainerOrigin.x + fragment.layoutFragmentFrame.minX
        return (left + last.typographicBounds.minX, left + last.typographicBounds.maxX)
    }
}
