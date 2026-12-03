import Testing
@testable import KiriKit

@Suite struct TextZoomScaleTests {
    @Test func aPinchScalesBySmallAmounts() {
        var scale = 1.0
        for _ in 0..<10 { scale = TextZoomScale.pinched(scale, by: 0.01) }
        // Ten small steps, each a little larger: smooth, not a jump.
        #expect(scale > 1.10 && scale < 1.11)
        #expect(TextZoomScale.pinched(1.5, by: -0.1) == 1.35)
    }

    @Test func itStaysWithinTheRange() {
        #expect(TextZoomScale.pinched(2.9, by: 0.5) == TextZoomScale.range.upperBound)
        #expect(TextZoomScale.pinched(0.7, by: -0.9) == TextZoomScale.range.lowerBound)
        #expect(TextZoomScale.scrolled(3, by: 1, precise: false) == 3)
    }

    @Test func aTrackpadScrollsSmoothlyAndAWheelBy10Percent() {
        #expect(abs(TextZoomScale.scrolled(1, by: TextZoomScale.scrollToDouble, precise: true) - 2) < 0.0001)
        #expect(abs(TextZoomScale.scrolled(1, by: -TextZoomScale.scrollToDouble, precise: true) - 0.6) < 0.0001)
        let small = TextZoomScale.scrolled(1, by: 4, precise: true)
        #expect(small > 1 && small < 1.02)
        #expect(abs(TextZoomScale.scrolled(1, by: 0.1, precise: false) - 1.1) < 0.0001)
        #expect(abs(TextZoomScale.scrolled(1.1, by: -12, precise: false) - 1) < 0.0001)
        #expect(TextZoomScale.scrolled(1.3, by: 0, precise: true) == 1.3)
    }

    @Test func aGestureSettlesOnAWholePercentOrOn100() {
        #expect(TextZoomScale.settled(1.234_56) == 1.23)
        #expect(TextZoomScale.settled(1.03) == 1)
        #expect(TextZoomScale.settled(0.97) == 1)
        #expect(TextZoomScale.settled(1.05) == 1.05)
        #expect(TextZoomScale.settled(9) == TextZoomScale.range.upperBound)
    }
}
