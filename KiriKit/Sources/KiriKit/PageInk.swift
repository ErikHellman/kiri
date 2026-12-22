import Foundation

// Lines drawn by hand on a PDF's pages, as far as it is geometry: smoothing
// what the mouse says while it moves, cutting it at the page's edge, saying
// the same line with few curves for the file, and how far a point is from
// it. The app does the rest with PDFKit (`PDFDrawing`, `InkAnnotation`).

/// The pen's three widths, in points of the page.
public enum PenWidth: Double, CaseIterable, Sendable {
    case thin = 1.5, medium = 3, thick = 6

    public var name: String {
        switch self {
        case .thin: "Thin"
        case .medium: "Medium"
        case .thick: "Thick"
        }
    }

    /// The one of the three a width in a file is, if it is one of them.
    public init?(near width: Double) {
        guard let found = Self.allCases.first(where: { abs($0.rawValue - width) < 0.05 }) else { return nil }
        self = found
    }
}

/// One line, from where the pen went down to where it was lifted. One
/// without steps is a dot.
public struct InkStroke: Sendable, Equatable {
    public enum Step: Sendable, Equatable {
        case line(CGPoint)
        case curve(CGPoint, CGPoint, CGPoint)

        public var end: CGPoint {
            switch self {
            case .line(let to), .curve(_, _, let to): to
            }
        }
    }

    public var start: CGPoint
    public var steps: [Step]

    public init(start: CGPoint, steps: [Step] = []) {
        self.start = start
        self.steps = steps
    }

    /// As straight lines, nowhere further from it than `tolerance`.
    public func flattened(tolerance: Double) -> [CGPoint] {
        var points = [start], from = start
        for step in steps {
            switch step {
            case .line(let to):
                points.append(to)
            case .curve(let a, let b, let to):
                // (The second differences bound how far a curve is from its chord.)
                let bend = max(length(from + b - a * 2), length(a + to - b * 2))
                let parts = min(200, max(1, Int((0.75 * bend / max(tolerance, 1e-4)).squareRoot().rounded(.up))))
                for i in 1...parts { points.append(i == parts ? to : Self.point(from, a, b, to, Double(i) / Double(parts))) }
            }
            from = step.end
        }
        return points
    }

    static func point(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ t: Double) -> CGPoint {
        let u = 1 - t
        return p0 * (u * u * u) + p1 * (3 * u * u * t) + p2 * (3 * u * t * t) + p3 * (t * t * t)
    }

    public func offset(x: Double, y: Double) -> InkStroke { map { CGPoint(x: Double($0.x) + x, y: Double($0.y) + y) } }

    func rounded(to unit: Double) -> InkStroke {
        map { CGPoint(x: (Double($0.x) / unit).rounded() * unit, y: (Double($0.y) / unit).rounded() * unit) }
    }

    public func map(_ change: (CGPoint) -> CGPoint) -> InkStroke {
        InkStroke(start: change(start), steps: steps.map { step in
            switch step {
            case .line(let to): .line(change(to))
            case .curve(let a, let b, let to): .curve(change(a), change(b), change(to))
            }
        })
    }
}

public enum InkLines {
    /// How far `point` is from the nearest of these lines (each a row of
    /// points; one point is a dot).
    public static func distance(from point: CGPoint, to lines: [[CGPoint]]) -> Double {
        var least = Double.infinity
        for line in lines {
            guard var from = line.first else { continue }
            least = min(least, length(point - from))
            for to in line.dropFirst() {
                let along = to - from, whole = dot(along, along)
                let t = whole > 0 ? max(0, min(1, dot(point - from, along) / whole)) : 0
                least = min(least, length(point - (from + along * t)))
                from = to
            }
        }
        return least
    }

    /// The smallest rectangle around the lines; null for none.
    public static func bounds(of lines: [[CGPoint]]) -> CGRect {
        var left = Double.infinity, right = -Double.infinity, bottom = Double.infinity, top = -Double.infinity
        for point in lines.joined() {
            left = min(left, Double(point.x))
            right = max(right, Double(point.x))
            bottom = min(bottom, Double(point.y))
            top = max(top, Double(point.y))
        }
        return left <= right ? CGRect(x: left, y: bottom, width: right - left, height: top - bottom) : .null
    }
}

/// A line while it is drawn. It is smoothed as it grows: only its last few
/// steps (`tail`) change with a new point, everything before (`settled`)
/// stays as it is. When the pen is lifted, `finished` says the same line
/// with fewer steps, too close to it for the difference to show.
public struct InkPen: Sendable {
    public let start: CGPoint
    public private(set) var settled: [InkStroke.Step] = []
    /// Points far enough apart to mean something: the mouse says whole
    /// pixels, so two that are side by side are mostly a stair.
    private var kept: [CGPoint]
    /// Where the pen is.
    private var last: CGPoint
    private let spacing: Double
    private let tolerance: Double
    /// To this fraction of a point places are written.
    private let unit: Double

    /// `scale`: how many points of the screen one of the page is.
    public init(at start: CGPoint, scale: Double) {
        self.start = start
        kept = [start]
        last = start
        spacing = 1.5 / scale
        tolerance = max(0.01, min(0.3, 0.25 / scale))
        unit = scale > 3 ? 0.001 : 0.01
    }

    public mutating func move(to point: CGPoint) {
        guard point != last else { return }
        last = point
        guard length(point - kept[kept.count - 1]) >= spacing else { return }
        kept.append(point)
        // The step around point i needs the smoothed i and i + 1, and those
        // the two points after them.
        while settledPoints + 3 < kept.count {
            settled += steps(kept, settledPoints...settledPoints)
            settledPoints += 1
        }
    }

    /// How many points the settled steps are around.
    private var settledPoints = 0

    /// From the end of `settled` to where the pen is.
    public var tail: [InkStroke.Step] {
        var points = kept
        if last != points[points.count - 1] { points.append(last) }
        guard points.count > 1 else { return [] }
        // (Only the end of the row is needed: a long line has many points.)
        let from = max(0, settledPoints - 3)
        let end = Array(points[from...])
        return steps(end, (settledPoints - from)...(end.count - 1), offset: from)
    }

    /// The steps around points `range` of `points`: from the middle before
    /// each to the middle after it, bent toward it. `offset`: how many
    /// points were left out before the first.
    private func steps(_ points: [CGPoint], _ range: ClosedRange<Int>, offset: Int = 0) -> [InkStroke.Step] {
        let end = points.count - 1
        /// Weighed with its neighbors, up to two on each side; the ends stay.
        func smooth(_ i: Int) -> CGPoint {
            switch min(i + offset, end - i, 2) {
            case 0: points[i]
            case 1: (points[i - 1] + points[i] * 2 + points[i + 1]) * 0.25
            default: (points[i - 2] + points[i + 2] + (points[i - 1] + points[i + 1]) * 4 + points[i] * 6) * 0.0625
            }
        }
        func middle(_ i: Int) -> CGPoint { (smooth(i) + smooth(i + 1)) * 0.5 }
        return range.map { i in
            if i == end { return .line(points[end]) }
            if i + offset == 0 { return .line(middle(0)) }
            let from = middle(i - 1), bend = smooth(i), to = middle(i)
            return .curve(from + (bend - from) * (2.0 / 3), to + (bend - to) * (2.0 / 3), to)
        }
    }

    /// The whole line as it was last seen.
    public var shown: InkStroke { InkStroke(start: start, steps: settled + tail) }

    public var finished: InkStroke {
        let steps = settled + tail
        guard !steps.isEmpty else { return InkStroke(start: start).rounded(to: unit) }
        var points = [start], from = start
        for step in steps {
            if case .curve(let a, let b, let to) = step { points.append(InkStroke.point(from, a, b, to, 0.5)) }
            if step.end != points[points.count - 1] { points.append(step.end) }
            from = step.end
        }
        return InkStroke(start: start, steps: CurveFit.steps(through: points, tolerance: tolerance)).rounded(to: unit)
    }
}

/// The pen on a page, which cuts a line at its edge: one that goes off the
/// page and comes back is two strokes of the same drawing.
public struct PagePen: Sendable {
    /// Those that are finished with, off the page.
    public private(set) var done: [InkPen] = []
    /// The one being drawn; nil while the pen is off the page.
    public private(set) var current: InkPen?
    private var last: CGPoint
    /// As far as the middle of a line goes: its edge then reaches the page's.
    private let room: CGRect
    private let scale: Double

    public init(at start: CGPoint, width: Double, scale: Double, page box: CGRect) {
        room = box.insetBy(dx: -width / 2, dy: -width / 2)
        self.scale = scale
        last = start
        current = InkPen(at: start, scale: scale)
    }

    public mutating func move(to point: CGPoint) {
        defer { last = point }
        guard let part = Self.part(from: last, to: point, inside: room) else {
            lift()
            return
        }
        if current == nil { current = InkPen(at: part.from, scale: scale) }
        current?.move(to: part.to)
        if part.to != point { lift() }
    }

    private mutating func lift() {
        if let current { done.append(current) }
        current = nil
    }

    public var strokes: [InkStroke] { (done + (current.map { [$0] } ?? [])).map(\.finished) }

    /// The part of a straight line that is inside `box`; nil for none.
    static func part(from a: CGPoint, to b: CGPoint, inside box: CGRect) -> (from: CGPoint, to: CGPoint)? {
        var enter = 0.0, leave = 1.0
        let along = b - a
        for (by, room) in [(-along.x, a.x - box.minX), (along.x, box.maxX - a.x), (-along.y, a.y - box.minY), (along.y, box.maxY - a.y)] {
            if by == 0 {
                if room < 0 { return nil }
            } else {
                let t = Double(room / by)
                if by < 0 { enter = max(enter, t) } else { leave = min(leave, t) }
            }
        }
        guard enter <= leave else { return nil }
        return (enter == 0 ? a : a + along * enter, leave == 1 ? b : a + along * leave)
    }
}

/// Few curves for many points: least squares, a curve at a time, split
/// where it is furthest off until it is close enough (P. J. Schneider, "An
/// Algorithm for Automatically Fitting Digitized Curves", 1990).
enum CurveFit {
    /// The most points one curve is tried on: trying costs their number.
    private static let most = 160

    static func steps(through points: [CGPoint], tolerance: Double) -> [InkStroke.Step] {
        guard points.count > 1 else { return [] }
        var steps: [InkStroke.Step] = []
        var from = 0
        while from < points.count - 1 {
            let to = min(points.count - 1, from + most)
            fit(points, from, to, tolerance, &steps)
            from = to
        }
        return joined(steps, from: points[0])
    }

    /// Straight lines that go on in the same direction as one: a row of
    /// points is fitted in parts.
    private static func joined(_ steps: [InkStroke.Step], from start: CGPoint) -> [InkStroke.Step] {
        var joined: [InkStroke.Step] = [], before = start
        for step in steps {
            if case .line(let to) = step, case .line(let middle)? = joined.last,
               InkLines.distance(from: middle, to: [[before, to]]) < 0.002 {
                joined[joined.count - 1] = .line(to)
            } else {
                before = joined.last?.end ?? start
                joined.append(step)
            }
        }
        return joined
    }

    /// Which way the line goes at point i.
    private static func direction(_ points: [CGPoint], _ i: Int) -> CGPoint {
        for far in [2, 1] {
            let along = points[min(points.count - 1, i + far)] - points[max(0, i - far)], size = length(along)
            if size > 0 { return along * (1 / size) }
        }
        return CGPoint(x: 1, y: 0)
    }

    private static func fit(_ points: [CGPoint], _ first: Int, _ last: Int, _ tolerance: Double, _ steps: inout [InkStroke.Step]) {
        let from = points[first], to = points[last]
        if InkLines.furthest(points, first, last) <= tolerance * 0.5 || last - first == 1 {
            steps.append(.line(to))
            return
        }
        let out = direction(points, first), back = direction(points, last) * -1
        var at = [0.0]
        for i in (first + 1)...last { at.append(at[at.count - 1] + length(points[i] - points[i - 1])) }
        let whole = at[at.count - 1]
        at = at.map { $0 / whole }
        var worst = (first + last) / 2
        for _ in 0..<4 {
            let curve = curve(points, first, at, out, back)
            var most = 0.0
            for i in (first + 1)..<last {
                let off = length(InkStroke.point(from, curve.a, curve.b, to, at[i - first]) - points[i])
                if off > most { (most, worst) = (off, i) }
            }
            if most <= tolerance {
                steps.append(.curve(curve.a, curve.b, to))
                return
            }
            // (Far off: better places along it won't do.)
            if most > tolerance * 6 { break }
            for i in (first + 1)..<last { at[i - first] = nearer(from, curve.a, curve.b, to, points[i], at[i - first]) }
        }
        fit(points, first, worst, tolerance, &steps)
        fit(points, worst, last, tolerance, &steps)
    }

    /// The curve that leaves along `out`, arrives along `back` and is nearest to the points.
    private static func curve(_ points: [CGPoint], _ first: Int, _ at: [Double], _ out: CGPoint, _ back: CGPoint) -> (a: CGPoint, b: CGPoint) {
        let from = points[first], to = points[first + at.count - 1]
        var c00 = 0.0, c01 = 0.0, c11 = 0.0, x0 = 0.0, x1 = 0.0
        for (i, t) in at.enumerated() {
            let u = 1 - t, b1 = 3 * u * u * t, b2 = 3 * u * t * t
            let left = out * b1, right = back * b2
            c00 += dot(left, left)
            c01 += dot(left, right)
            c11 += dot(right, right)
            let rest = points[first + i] - (from * (u * u * u + b1) + to * (b2 + t * t * t))
            x0 += dot(left, rest)
            x1 += dot(right, rest)
        }
        let size = c00 * c11 - c01 * c01, chord = length(to - from)
        var a = 0.0, b = 0.0
        if abs(size) > 1e-12 {
            a = (x0 * c11 - x1 * c01) / size
            b = (c00 * x1 - c01 * x0) / size
        }
        // (Backward, or wildly far: a plain bend instead.)
        if a < chord * 1e-3 || b < chord * 1e-3 || a > chord * 8 || b > chord * 8 { (a, b) = (chord / 3, chord / 3) }
        return (from + out * a, to + back * b)
    }

    /// A better place along the curve for `point` than `t`: a step of Newton's.
    private static func nearer(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, _ point: CGPoint, _ t: Double) -> Double {
        let u = 1 - t
        let off = InkStroke.point(p0, p1, p2, p3, t) - point
        let speed = (p1 - p0) * (3 * u * u) + (p2 - p1) * (6 * u * t) + (p3 - p2) * (3 * t * t)
        let turn = (p2 - p1 * 2 + p0) * (6 * u) + (p3 - p2 * 2 + p1) * (6 * t)
        let below = dot(speed, speed) + dot(off, turn)
        return abs(below) < 1e-12 ? t : max(0, min(1, t - dot(off, speed) / below))
    }
}

extension InkLines {
    /// How far the points between two of a row are from the straight line
    /// between those two, at most.
    static func furthest(_ points: [CGPoint], _ first: Int, _ last: Int) -> Double {
        let line = [[points[first], points[last]]]
        return points[first...last].reduce(0) { max($0, distance(from: $1, to: line)) }
    }
}

private func + (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x + b.x, y: a.y + b.y) }
private func - (a: CGPoint, b: CGPoint) -> CGPoint { CGPoint(x: a.x - b.x, y: a.y - b.y) }
private func * (a: CGPoint, by: Double) -> CGPoint { CGPoint(x: Double(a.x) * by, y: Double(a.y) * by) }
private func dot(_ a: CGPoint, _ b: CGPoint) -> Double { Double(a.x * b.x + a.y * b.y) }
private func length(_ a: CGPoint) -> Double { dot(a, a).squareRoot() }
