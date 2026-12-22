import Foundation
import Testing
@testable import KiriKit

@Suite struct PageInkTests {
    private let page = CGRect(x: 0, y: 0, width: 400, height: 500)

    /// A line as a hand draws it with a mouse: whole pixels, `count` of them.
    private func wavy(_ count: Int, scale: Double = 1) -> [CGPoint] {
        (0..<count).map { i in
            let t = Double(i) / 40
            let x = 200 + 150 * cos(t * 0.71) * cos(t * 0.05), y = 250 + 180 * sin(t) * cos(t * 0.03)
            return CGPoint(x: (x * scale).rounded() / scale, y: (y * scale).rounded() / scale)
        }
    }

    private func drawn(_ points: [CGPoint], scale: Double = 1) -> InkPen {
        var pen = InkPen(at: points[0], scale: scale)
        for point in points.dropFirst() { pen.move(to: point) }
        return pen
    }

    /// How far any point of one is from the other, both ways.
    /// (`every`: only looks at some of the points, for a long line.)
    private func apart(_ a: InkStroke, _ b: InkStroke, every: Int = 1) -> Double {
        let one = a.flattened(tolerance: 0.005), other = b.flattened(tolerance: 0.005)
        func off(_ points: [CGPoint], _ line: [CGPoint]) -> Double { stride(from: 0, to: points.count, by: every).reduce(0) { max($0, InkLines.distance(from: points[$1], to: [line])) } }
        return max(off(one, other), off(other, one))
    }

    @Test func liftingThePenChangesNothingThatShows() {
        for scale in [0.5, 1, 2, 8] {
            let pen = drawn(wavy(700, scale: scale), scale: scale)
            let off = apart(pen.shown, pen.finished) * scale
            #expect(off < 0.25, "\(off) points of the screen at \(scale)")
        }
    }

    @Test func fewStepsAreLeft() {
        let points = wavy(10_000)
        let pen = drawn(points), finished = pen.finished
        #expect(finished.steps.count < points.count / 5, "\(finished.steps.count) steps")
        #expect(apart(pen.shown, finished, every: 97) < 0.4)
    }

    @Test func whatIsSettledStays() {
        let points = wavy(300)
        var pen = InkPen(at: points[0], scale: 1)
        for point in points.dropFirst() {
            let before = pen.settled
            pen.move(to: point)
            #expect(Array(pen.settled.prefix(before.count)) == before)
            #expect(pen.tail.count <= 5)
            #expect(pen.tail.last?.end == point)
        }
        // Drawn a point at a time it is what it would be all at once.
        let steps = pen.settled + pen.tail
        #expect(steps.count >= 100)
        #expect(zip(steps, steps.dropFirst()).allSatisfy { $0.end != $1.end })
    }

    @Test func itStartsAndEndsWhereThePenDid() {
        let points = wavy(120), finished = drawn(points).finished
        #expect(abs(finished.start.x - points[0].x) < 0.01 && abs(finished.start.y - points[0].y) < 0.01)
        let end = finished.steps.last?.end ?? .zero
        #expect(abs(end.x - points[119].x) < 0.01 && abs(end.y - points[119].y) < 0.01)
    }

    @Test func aStraightLineIsOneStep() {
        let pen = drawn((0...100).map { CGPoint(x: Double($0), y: Double($0) * 2) })
        #expect(pen.finished.steps == [.line(CGPoint(x: 100, y: 200))])
    }

    @Test func stairsAreSmoothed() {
        // A slow line at a slight angle: pixels go up one every four.
        let points = (0...200).map { CGPoint(x: Double($0), y: (Double($0) / 4).rounded(.down)) }
        let line = drawn(points).finished.flattened(tolerance: 0.01)
        let off = line.dropFirst(3).dropLast(3).map { abs(Double($0.y) - (Double($0.x) / 4 - 0.375)) }.max() ?? 1
        #expect(off < 0.35, "\(off)")
    }

    @Test func aClickIsADot() {
        let pen = InkPen(at: CGPoint(x: 10, y: 20), scale: 1)
        #expect(pen.finished == InkStroke(start: CGPoint(x: 10, y: 20)))
        #expect(pen.finished.flattened(tolerance: 0.1) == [CGPoint(x: 10, y: 20)])
    }

    @Test func aSharpTurnIsHardlyRounded() {
        let up = (0...50).map { CGPoint(x: Double($0), y: Double($0)) }, down = (1...50).map { CGPoint(x: 50 + Double($0), y: 50 - Double($0)) }
        let pen = drawn(up + down)
        #expect(InkLines.distance(from: CGPoint(x: 50, y: 50), to: [pen.finished.flattened(tolerance: 0.01)]) < 2)
        #expect(apart(pen.shown, pen.finished) < 0.4)
    }

    @Test func backAndForthOverItself() {
        let pen = drawn((0..<400).map { CGPoint(x: 100 + Double(abs($0 % 80 - 40)), y: 100) })
        #expect(apart(pen.shown, pen.finished) < 0.4)
    }

    @Test func itIsCutAtThePagesEdge() {
        var pen = PagePen(at: CGPoint(x: 390, y: 100), width: 4, scale: 1, page: page)
        for x in stride(from: 394.0, through: 430, by: 4) { pen.move(to: CGPoint(x: x, y: 100)) }
        #expect(pen.current == nil && pen.done.count == 1)
        for x in stride(from: 430.0, through: 380, by: -4) { pen.move(to: CGPoint(x: x, y: 200)) }
        #expect(pen.strokes.count == 2)
        let bounds = InkLines.bounds(of: pen.strokes.map { $0.flattened(tolerance: 0.1) })
        #expect(abs(bounds.maxX - 402) < 0.01, "\(bounds)")
        #expect(abs((pen.strokes.last?.start.y ?? 0) - 200) < 0.01)
    }

    @Test func pastACornerIsNothing() {
        var pen = PagePen(at: CGPoint(x: 10, y: 10), width: 2, scale: 1, page: page)
        pen.move(to: CGPoint(x: -20, y: 10))
        pen.move(to: CGPoint(x: -20, y: -20))
        pen.move(to: CGPoint(x: 10, y: -20))
        #expect(pen.strokes.count == 1)
        // Right across a corner in one go.
        pen.move(to: CGPoint(x: -20, y: 20))
        #expect(pen.strokes.count == 1)
        pen.move(to: CGPoint(x: 30, y: 20))
        #expect(pen.strokes.count == 2)
        #expect(PagePen.part(from: CGPoint(x: -10, y: 5), to: CGPoint(x: 410, y: 5), inside: page).map { [$0.from.x, $0.to.x] } == [0, 400])
    }

    @Test func distanceIsToTheLine() {
        let line = [[CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)]]
        #expect(InkLines.distance(from: CGPoint(x: 50, y: 3), to: line) == 3)
        #expect(InkLines.distance(from: CGPoint(x: 50, y: 50), to: line) == 50)
        #expect(InkLines.distance(from: CGPoint(x: 103, y: 104), to: line) == 5)
        #expect(InkLines.distance(from: .zero, to: [[CGPoint(x: 3, y: 4)]]) == 5)
        #expect(InkLines.distance(from: .zero, to: []) == .infinity)
    }

    @Test func aFlattenedCurveIsClose() {
        let stroke = InkStroke(start: .zero, steps: [.curve(CGPoint(x: 0, y: 100), CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 0))])
        let coarse = stroke.flattened(tolerance: 0.5), fine = stroke.flattened(tolerance: 0.001)
        #expect(coarse.count < 20)
        #expect(fine.allSatisfy { InkLines.distance(from: $0, to: [coarse]) < 0.5 })
    }

    @Test func thePensColorsAreALines() {
        #expect(MarkColor.allCases.allSatisfy { $0.value(with: .pen) == $0.value(for: .underline) })
        #expect(AnnotationTool.pen.mark == nil && !AnnotationTool.pen.isForOne && AnnotationTool.note.isForOne)
        #expect(PenWidth(near: 3.01) == .medium && PenWidth(near: 4) == nil)
    }

    /// The check before a save swaps the files: a line that lost its points,
    /// or its width, is not the same drawing.
    @Test func aWrittenLineIsComparedByItsPointsAndWidth() {
        let points = [CGPoint(x: 10, y: 10), CGPoint(x: 50, y: 40), CGPoint(x: 90, y: 10)]
        func one(_ points: [CGPoint], _ width: Double = 3) -> [AnnotationPrint] {
            [AnnotationPrint(subtype: "Ink", rect: CGRect(x: 8, y: 8, width: 84, height: 34), ink: .init(points: points, width: width))]
        }
        #expect(AnnotationPrint.agree(one(points), one(points.map { CGPoint(x: $0.x + 0.004, y: $0.y - 0.004) }, 3.001)))
        #expect(!AnnotationPrint.agree(one(points), one([points[0], CGPoint(x: 50, y: 41), points[2]])))
        #expect(!AnnotationPrint.agree(one(points), one(Array(points.dropLast()))))
        #expect(!AnnotationPrint.agree(one(points), one([])))
        #expect(!AnnotationPrint.agree(one(points), one(points, 1.5)))
        // Another app's, which is not compared by its points.
        #expect(AnnotationPrint.agree(one(points), [AnnotationPrint(subtype: "Ink", rect: CGRect(x: 8, y: 8, width: 84, height: 34))]))
    }
}
