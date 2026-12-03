import Foundation

/// The text size as a pinch, or a scroll with ⌘ held, changes it: smoothly,
/// as far as the gesture goes, within `range`. As the gesture ends it is
/// rounded to a whole percent, and settles on 100% when it is close.
public enum TextZoomScale {
    /// The smallest and largest text size a gesture goes to.
    public static let range: ClosedRange<Double> = 0.6...3
    /// How far a trackpad scrolls (points) to double the size.
    public static let scrollToDouble = 280.0
    /// A mouse wheel's notch: 10% larger or smaller.
    public static let notch = 1.1

    /// `scale` magnified by a pinch's `magnification` (0.1 is 10% larger).
    public static func pinched(_ scale: Double, by magnification: Double) -> Double {
        clamped(scale * max(0.5, 1 + magnification))
    }

    /// `scale` after a scroll of `delta` points (positive for larger);
    /// `precise` for a trackpad's, otherwise a wheel's notch is 10%
    /// whatever its size.
    public static func scrolled(_ scale: Double, by delta: Double, precise: Bool) -> Double {
        guard delta != 0 else { return scale }
        guard precise else { return clamped(delta > 0 ? scale * notch : scale / notch) }
        return clamped(scale * pow(2, delta / scrollToDouble))
    }

    /// Where a gesture leaves the size: a whole percent, and 100% when it
    /// ended within 4% of it.
    public static func settled(_ scale: Double) -> Double {
        let scale = clamped(scale)
        if abs(scale - 1) < 0.04 { return 1 }
        return (scale * 100).rounded() / 100
    }

    private static func clamped(_ scale: Double) -> Double {
        min(range.upperBound, max(range.lowerBound, scale))
    }
}
