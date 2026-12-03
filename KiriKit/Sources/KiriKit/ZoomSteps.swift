import Foundation

/// Turns a pinch, or a scroll with ⌘ held, into whole steps of the text
/// size (View ▸ Bigger Text and Smaller Text), as the gesture goes: a
/// pinch's magnification and a trackpad's scrolling add up until they are
/// a step, and each notch of a mouse wheel is one. Turning the other way
/// starts afresh, so a step back comes as quickly as the step forward.
public struct ZoomSteps: Sendable, Equatable {
    /// How much a pinch magnifies (added up) for a step.
    public static let pinchStep = 0.16
    /// How far a trackpad scrolls (points) for a step.
    public static let scrollStep = 40.0

    private var pending = 0.0

    public init() {}

    /// A new gesture: what was left of the last one is dropped.
    public mutating func reset() { pending = 0 }

    /// Adds a pinch's `magnification` (an event's, >0 apart); returns the
    /// steps it makes, positive for bigger.
    public mutating func pinch(_ magnification: Double) -> Int {
        add(magnification, per: Self.pinchStep)
    }

    /// Adds a scroll of `delta` points (positive for bigger); `precise`
    /// for a trackpad's, otherwise a wheel's notch is one step whatever
    /// its size.
    public mutating func scroll(_ delta: Double, precise: Bool) -> Int {
        guard precise else {
            pending = 0
            return delta > 0 ? 1 : delta < 0 ? -1 : 0
        }
        return add(delta, per: Self.scrollStep)
    }

    private mutating func add(_ amount: Double, per step: Double) -> Int {
        guard amount != 0 else { return 0 }
        if pending != 0, (pending > 0) != (amount > 0) { pending = 0 }
        pending += amount
        let steps = Int((pending / step).rounded(.towardZero))
        pending -= Double(steps) * step
        return steps
    }
}
