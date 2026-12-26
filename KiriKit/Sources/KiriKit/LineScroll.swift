/// Scrolling through lines that wrap, in a view that keeps its own scroll
/// position (the viewer of a large file). The position at the top is a line
/// with how much of its height has gone out of sight: 41.5 is halfway through
/// line 41 (0-based), whether that line is one visual line high or fifty.
/// So a position means the same in any width, and the lines above it need
/// no layout: only those that a move goes over are asked for their height.
///
/// Heights and distances are in visual lines, which are all equally high.
public struct LineScroll {
    /// One visual line: the line it is of, and which one of it.
    public struct Place: Equatable, Sendable {
        public var line: Int
        public var visualLine: Int

        public init(line: Int, visualLine: Int) {
            self.line = line
            self.visualLine = visualLine
        }
    }

    /// How many lines there are.
    public let count: Int
    /// How many visual lines a line has, at least one.
    private let height: (Int) -> Int

    public init(count: Int, height: @escaping (Int) -> Int) {
        self.count = count
        self.height = height
    }

    /// The position `distance` visual lines below `top` (above, when it is
    /// negative), from 0 to `count`.
    public func top(_ top: Double, movedBy distance: Double) -> Double {
        guard count > 0 else { return 0 }
        guard distance != 0 else { return min(max(0, top), Double(count)) }
        var line = min(max(0, Int(top.rounded(.down))), count - 1)
        var left = (top - Double(line)) * Double(height(line)) + distance
        while left < 0 {
            guard line > 0 else { return 0 }
            line -= 1
            left += Double(height(line))
        }
        while line < count {
            let h = Double(height(line))
            if left < h { return Double(line) + left / h }
            left -= h
            line += 1
        }
        return Double(count)
    }

    /// The furthest position at the top: the one that shows the end of the
    /// last line at the bottom of a view `visible` visual lines high.
    public func lastTop(showing visible: Double) -> Double {
        guard visible > 0 else { return Double(count) }
        var line = count, left = visible
        while line > 0 {
            line -= 1
            let h = Double(height(line))
            if left <= h { return Double(line) + (h - left) / h }
            left -= h
        }
        return 0
    }

    /// The visual line at `position`; the last one for a position past the end.
    public func place(at position: Double) -> Place {
        guard count > 0, position > 0 else { return Place(line: 0, visualLine: 0) }
        let line = min(Int(position.rounded(.down)), count - 1)
        let h = height(line)
        // (A fraction such as a third is not exact: just below a visual
        // line's start is that line.)
        let within = (position - Double(line)) * Double(h) + 1e-4
        return Place(line: line, visualLine: min(max(0, Int(within)), h - 1))
    }

    /// The position with `place` at the top.
    public func top(of place: Place) -> Double {
        Double(place.line) + Double(place.visualLine) / Double(height(place.line))
    }

    /// The place `steps` visual lines below `place` (above, when negative),
    /// no further than the first and the last one.
    public func place(_ place: Place, movedBy steps: Int) -> Place {
        guard count > 0 else { return Place(line: 0, visualLine: 0) }
        var line = place.line, at = place.visualLine + steps
        while at < 0 {
            guard line > 0 else { return Place(line: 0, visualLine: 0) }
            line -= 1
            at += height(line)
        }
        while true {
            let h = height(line)
            if at < h { return Place(line: line, visualLine: at) }
            guard line < count - 1 else { return Place(line: line, visualLine: h - 1) }
            at -= h
            line += 1
        }
    }

    /// How many visual lines `to` is below `from` (negative: above). Two
    /// positions further apart than `limit` give the limit or a little more:
    /// the lines between them are not all asked.
    public func distance(from: Double, to: Double, atMost limit: Double) -> Double {
        if to < from { return -distance(from: to, to: from, atMost: limit) }
        guard count > 0 else { return 0 }
        let last = min(max(0, Int(to.rounded(.down))), count - 1)
        var line = min(max(0, Int(from.rounded(.down))), last)
        var sum = -(from - Double(line)) * Double(height(line))
        while line < last, sum < limit {
            sum += Double(height(line))
            line += 1
        }
        return line < last ? sum : sum + (to - Double(last)) * Double(height(last))
    }
}
