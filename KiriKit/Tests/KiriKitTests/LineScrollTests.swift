import Testing
@testable import KiriKit

@Suite struct LineScrollTests {
    /// Lines of 1, 4, 1, 10 and 2 visual lines.
    private let heights = [1, 4, 1, 10, 2]
    private var wrapped: LineScroll { LineScroll(count: heights.count) { heights[$0] } }

    @Test func linesThatDoNotWrapAreAllOneHigh() {
        let plain = LineScroll(count: 100) { _ in 1 }
        #expect(plain.top(10, movedBy: 5.5) == 15.5)
        #expect(plain.top(10, movedBy: -3) == 7)
        #expect(plain.lastTop(showing: 30) == 70)
        #expect(plain.lastTop(showing: 30.5) == 69.5)
        #expect(plain.distance(from: 10, to: 15.5, atMost: 100) == 5.5)
    }

    @Test func aMoveCountsVisualLines() {
        #expect(wrapped.top(0, movedBy: 1) == 1)
        // Into the second line: a quarter of it has gone.
        #expect(wrapped.top(0, movedBy: 2) == 1.25)
        #expect(wrapped.top(1.25, movedBy: 3) == 2)
        #expect(wrapped.top(1.25, movedBy: 4) == 3)
        #expect(wrapped.top(1.25, movedBy: 9) == 3.5)
        #expect(wrapped.top(3.5, movedBy: -9) == 1.25)
        #expect(wrapped.top(3.5, movedBy: -5) == 3)
        #expect(wrapped.top(2.5, movedBy: 0) == 2.5)
    }

    @Test func aMoveStopsAtTheEnds() {
        #expect(wrapped.top(1.25, movedBy: -50) == 0)
        #expect(wrapped.top(1.25, movedBy: 50) == 5)
        #expect(LineScroll(count: 0) { _ in 1 }.top(0, movedBy: 3) == 0)
    }

    @Test func theLastTopShowsTheLastLineAtTheBottom() {
        // 2 + 4 of the 10 fill six.
        #expect(wrapped.lastTop(showing: 6) == 3.6)
        #expect(wrapped.lastTop(showing: 12) == 3)
        #expect(wrapped.lastTop(showing: 13) == 2)
        #expect(wrapped.lastTop(showing: 1) == 4.5)
        // All of it fits: nothing to scroll.
        #expect(wrapped.lastTop(showing: 18) == 0)
        #expect(wrapped.lastTop(showing: 40) == 0)
        // A view with no height yet.
        #expect(wrapped.lastTop(showing: -3) == 5)
    }

    @Test func theLastTopLooksAtNoMoreLinesThanItShows() {
        var asked: Set<Int> = []
        let long = LineScroll(count: 100_000_000) { asked.insert($0); return 3 }
        #expect(long.lastTop(showing: 60) == 99_999_980)
        #expect(asked.count <= 21)
    }

    @Test func aPlaceIsAVisualLineOfItsLine() {
        #expect(wrapped.place(at: 0) == LineScroll.Place(line: 0, visualLine: 0))
        #expect(wrapped.place(at: 1.25) == LineScroll.Place(line: 1, visualLine: 1))
        #expect(wrapped.place(at: 1.3) == LineScroll.Place(line: 1, visualLine: 1))
        #expect(wrapped.place(at: 3.95) == LineScroll.Place(line: 3, visualLine: 9))
        // Past the end: the last one.
        #expect(wrapped.place(at: 5) == LineScroll.Place(line: 4, visualLine: 1))
        #expect(wrapped.place(at: -1) == LineScroll.Place(line: 0, visualLine: 0))
        // There and back, for every one (a third or a tenth is not exact).
        for (line, height) in heights.enumerated() {
            for v in 0..<height {
                let place = LineScroll.Place(line: line, visualLine: v)
                #expect(wrapped.place(at: wrapped.top(of: place)) == place)
            }
        }
        let thirds = LineScroll(count: 100_000_000) { _ in 997 }
        for v in 0..<997 {
            let place = LineScroll.Place(line: 99_999_999, visualLine: v)
            #expect(thirds.place(at: thirds.top(of: place)) == place)
        }
    }

    @Test func aStepGoesFromVisualLineToVisualLine() {
        #expect(wrapped.place(.init(line: 1, visualLine: 3), movedBy: 1) == .init(line: 2, visualLine: 0))
        #expect(wrapped.place(.init(line: 2, visualLine: 0), movedBy: -1) == .init(line: 1, visualLine: 3))
        #expect(wrapped.place(.init(line: 0, visualLine: 0), movedBy: 7) == .init(line: 3, visualLine: 1))
        #expect(wrapped.place(.init(line: 3, visualLine: 1), movedBy: -7) == .init(line: 0, visualLine: 0))
        #expect(wrapped.place(.init(line: 0, visualLine: 0), movedBy: 100) == .init(line: 4, visualLine: 1))
        #expect(wrapped.place(.init(line: 3, visualLine: 1), movedBy: -100) == .init(line: 0, visualLine: 0))
    }

    @Test func theDistanceBetweenTwoPlaces() {
        #expect(wrapped.distance(from: 0, to: 1.25, atMost: 100) == 2)
        #expect(wrapped.distance(from: 1.25, to: 3.5, atMost: 100) == 9)
        #expect(wrapped.distance(from: 1.25, to: 1.75, atMost: 100) == 2)
        #expect(wrapped.distance(from: 3.5, to: 1.25, atMost: 100) == -9)
        // Far off, it stops looking.
        var asked = 0
        let long = LineScroll(count: 100_000_000) { _ in asked += 1; return 2 }
        #expect(long.distance(from: 0, to: 90_000_000, atMost: 50) >= 50)
        #expect(asked < 60)
    }
}
