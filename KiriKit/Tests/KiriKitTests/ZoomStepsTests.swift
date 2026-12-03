import Testing
@testable import KiriKit

@Suite struct ZoomStepsTests {
    @Test func aPinchAddsUpToAStep() {
        var steps = ZoomSteps()
        #expect(steps.pinch(0.05) == 0)
        #expect(steps.pinch(0.05) == 0)
        #expect(steps.pinch(0.07) == 1)
        // What was over the step counts towards the next one.
        #expect(steps.pinch(0.15) == 1)
    }

    @Test func aWidePinchIsSeveralSteps() {
        var steps = ZoomSteps()
        #expect(steps.pinch(0.5) == 3)
        #expect(steps.pinch(-0.5) == -3)
    }

    @Test func turningBackStartsAfresh() {
        var steps = ZoomSteps()
        #expect(steps.pinch(0.15) == 0)
        // Not first undoing the 0.15 that wasn't a step yet.
        #expect(steps.pinch(-0.16) == -1)
    }

    @Test func aNewGestureForgetsTheLast() {
        var steps = ZoomSteps()
        #expect(steps.pinch(0.15) == 0)
        steps.reset()
        #expect(steps.pinch(0.02) == 0)
    }

    @Test func aWheelNotchIsAStepAndATrackpadAddsUp() {
        var steps = ZoomSteps()
        #expect(steps.scroll(0.1, precise: false) == 1)
        #expect(steps.scroll(-3, precise: false) == -1)
        #expect(steps.scroll(0, precise: false) == 0)
        #expect(steps.scroll(30, precise: true) == 0)
        #expect(steps.scroll(30, precise: true) == 1)
        #expect(steps.scroll(-85, precise: true) == -2)
    }
}
