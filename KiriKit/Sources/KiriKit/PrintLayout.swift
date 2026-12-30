import Foundation

/// Where things go on a sheet of paper (File ▸ Print…). All sizes are in
/// points of the paper, before the scale of the print window: the view that
/// prints has more room at a smaller scale, and draws its things as large as
/// they are at full scale.
public enum PrintLayout {
    /// Whether a page or a picture is turned a quarter to print on `room`:
    /// one of them is wide and the other is tall, and it is larger that way.
    public static func turns(_ size: CGSize, in room: CGSize) -> Bool {
        guard size.width > 0, size.height > 0, room.width > 0, room.height > 0 else { return false }
        return fit(CGSize(width: size.height, height: size.width), in: room) > fit(size, in: room)
    }

    /// How much of its size a page or a picture has on `room`: all of it, or
    /// less if it is too large. Nothing is made larger.
    public static func fit(_ size: CGSize, in room: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0, room.width > 0, room.height > 0 else { return 1 }
        return min(1, room.width / size.width, room.height / size.height)
    }

    /// Where it goes, in the middle. `scale` is the print window's: at 50%
    /// what is drawn has two times the room, and so it prints at half the size.
    public static func place(_ size: CGSize, in room: CGSize, scale: CGFloat = 1) -> CGRect {
        let fit = fit(size, in: room), scale = scale > 0 ? scale : 1
        let shown = CGSize(width: size.width * fit, height: size.height * fit)
        return CGRect(x: (room.width / scale - shown.width) / 2, y: (room.height / scale - shown.height) / 2,
                      width: shown.width, height: shown.height)
    }

    /// How many pages `rows` rows of text take: an empty text takes one.
    public static func pages(rows: Int, perPage: Int) -> Int {
        max(1, (rows + max(1, perPage) - 1) / max(1, perPage))
    }
}

/// A text cut into the rows it takes on paper, where every line wraps.
///
/// The letters of the editor's fonts all have one width, so for most text
/// this is only counting, and a long file takes no time. Only a row with
/// other characters (such as emoji or Chinese) is measured by the caller.
public struct PrintRow: Equatable, Sendable {
    /// The line of the text (0-based).
    public let line: Int
    /// Its characters (UTF-16), without the line's end.
    public let range: Range<Int>
    /// It is the first row of its line: the one that has the line number.
    public let isFirst: Bool

    public init(line: Int, range: Range<Int>, isFirst: Bool) {
        self.line = line
        self.range = range
        self.isFirst = isFirst
    }

    /// The rows of the text `units`, whose lines are `lines`. A row holds
    /// `columns` letters, and a tab goes to the next multiple of `tab`.
    /// `measure` says how many of the characters in a range, from its start,
    /// go on one row.
    public static func rows(of units: [UInt16], lines: LineIndex, columns: Int, tab: Int, measure: (Range<Int>) -> Int) -> [PrintRow] {
        let columns = max(1, columns), tab = max(1, tab)
        var rows: [PrintRow] = []
        rows.reserveCapacity(lines.lineCount)
        units.withUnsafeBufferPointer { units in
            for line in 0..<lines.lineCount {
                var range = lines.range(ofLine: line)
                if range.upperBound > range.lowerBound, units[range.upperBound - 1] == 0x0D { range = range.lowerBound..<range.upperBound - 1 }
                var start = range.lowerBound
                repeat {
                    let end = end(ofRowAt: start, to: range.upperBound, in: units, columns: columns, tab: tab, measure: measure)
                    rows.append(PrintRow(line: line, range: start..<end, isFirst: start == range.lowerBound))
                    start = end
                } while start < range.upperBound
            }
        }
        return rows
    }

    private static func end(ofRowAt start: Int, to end: Int, in units: UnsafeBufferPointer<UInt16>, columns: Int, tab: Int,
                            measure: (Range<Int>) -> Int) -> Int {
        var column = 0, afterSpace = start, at = start
        while at < end {
            let unit = units[at]
            switch unit {
            case 0x20:
                // (Spaces at the end of a row can go over its edge.)
                afterSpace = at + 1
                column += 1
            case 0x09:
                if column >= columns { return max(afterSpace, start + 1) }
                afterSpace = at + 1
                column = (column / tab + 1) * tab
            case 0x21...0x7E:
                column += 1
                if column > columns { return afterSpace > start ? afterSpace : at }
            default:
                return measured(from: start, to: end, in: units, columns: columns, measure: measure)
            }
            at += 1
        }
        return end
    }

    /// Asks for one row, with as much text as can go on one and not much
    /// more: a line can be as long as the file.
    private static func measured(from start: Int, to end: Int, in units: UnsafeBufferPointer<UInt16>, columns: Int, measure: (Range<Int>) -> Int) -> Int {
        var limit = min(end, start + columns * 4 + 64)
        // (Not between the halves of a character.)
        if limit < end, units[limit] & 0xFC00 == 0xDC00 { limit += 1 }
        return start + min(max(1, measure(start..<limit)), limit - start)
    }
}
