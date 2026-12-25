/// Where the text or its preview is scrolled to, in terms that the other
/// one understands (Sync Scrolling): the preview's page script (`preview.js`)
/// has the same arithmetic.
///
/// The line alone can't do it near the end: the two sides have different
/// heights, so the last line reaches the top of neither. Over the last
/// screen the place goes over from the line to the end, so both sides get
/// to their ends together.
public struct ScrollPlace: Equatable, Sendable {
    /// The line at the top (1-based), and how far into it: 41.5 is halfway
    /// through line 41.
    public var line: Double
    /// How far the end is, in screens: 1 for a screen or more, 0 at the end.
    public var rest: Double

    public init(line: Double, rest: Double) {
        self.line = line
        self.rest = rest
    }

    /// `rest` for a view `height` high, scrolled to `offset` of at most
    /// `end`. (With less than a screen to scroll, all of it counts as one,
    /// so the top is a whole screen away from the end.)
    public static func rest(offset: Double, end: Double, height: Double) -> Double {
        let screen = min(height, end)
        guard screen > 0 else { return 1 }
        return min(max((end - offset) / screen, 0), 1)
    }

    /// Where a view that scrolls to at most `end` shows this place, when
    /// `line` is at the top at `y`.
    public func offset(lineAt y: Double, end: Double) -> Double {
        guard end > 0 else { return 0 }
        return end - rest * (end - min(max(y, 0), end))
    }
}
