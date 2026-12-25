import Testing
@testable import KiriKit

@Suite struct ScrollPlaceTests {
    @Test func restIsAScreenUntilTheLastOne() {
        #expect(ScrollPlace.rest(offset: 0, end: 5000, height: 800) == 1)
        #expect(ScrollPlace.rest(offset: 4200, end: 5000, height: 800) == 1)
        #expect(ScrollPlace.rest(offset: 4600, end: 5000, height: 800) == 0.5)
        #expect(ScrollPlace.rest(offset: 5000, end: 5000, height: 800) == 0)
        // Bouncing past either end.
        #expect(ScrollPlace.rest(offset: 5040, end: 5000, height: 800) == 0)
        #expect(ScrollPlace.rest(offset: -40, end: 5000, height: 800) == 1)
    }

    @Test func aShortTextStartsAtTheTop() {
        #expect(ScrollPlace.rest(offset: 0, end: 100, height: 800) == 1)
        #expect(ScrollPlace.rest(offset: 50, end: 100, height: 800) == 0.5)
        // Nothing to scroll.
        #expect(ScrollPlace.rest(offset: 0, end: 0, height: 800) == 1)
        #expect(ScrollPlace.rest(offset: 0, end: -20, height: 800) == 1)
    }

    @Test func theLineIsAtTheTopAndTheEndsMeet() {
        #expect(ScrollPlace(line: 12, rest: 1).offset(lineAt: 700, end: 3000) == 700)
        #expect(ScrollPlace(line: 90, rest: 0).offset(lineAt: 2100, end: 3000) == 3000)
        #expect(ScrollPlace(line: 1, rest: 1).offset(lineAt: 0, end: 3000) == 0)
        // A line that can't get to the top: as far as it goes.
        #expect(ScrollPlace(line: 99, rest: 1).offset(lineAt: 3400, end: 3000) == 3000)
        #expect(ScrollPlace(line: 5, rest: 0.5).offset(lineAt: 40, end: -10) == 0)
    }

    /// Scrolling one way never moves the other side back.
    @Test func goesOneWay() {
        var last = -1.0
        for step in 0...500 {
            let offset = Double(step) * 10
            let place = ScrollPlace(line: 1 + offset / 20, rest: ScrollPlace.rest(offset: offset, end: 5000, height: 800))
            let other = place.offset(lineAt: offset * 0.55, end: 3000)
            #expect(other >= last)
            last = other
        }
        #expect(last == 3000)
    }
}
