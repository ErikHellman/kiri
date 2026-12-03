import AppKit
import KiriKit

/// A view that zooms what it shows with a pinch or a scroll with ⌘ held
/// (`ZoomGestures`).
protocol ZoomTarget: NSView {
    /// `event`, a pinch (`.magnify`) or a ⌘-scroll, is over this view.
    /// True: it is done with; false: it goes on to the view under the
    /// pointer as usual (which zooms by itself, as a picture's scroll view
    /// does); nil: not this view's, so the view around it is asked.
    func zoomGesture(_ event: NSEvent) -> Bool?
}

/// Pinch to zoom, and scroll with ⌘ held, wherever a file shows: over text
/// (the editor, a large file, an archive's list) they change the text
/// size, as View ▸ Bigger Text and Smaller Text do; a picture, a video, a
/// Markdown preview and its diagrams, and an SVG's picture zoom themselves.
/// The view under the pointer, or the nearest view around it that is a
/// `ZoomTarget`, takes the gesture.
///
/// One monitor for the whole app, set up as it finishes launching; any
/// other scroll goes straight on.
enum ZoomGestures {
    private static var monitor: Any?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { event in
            // (Local monitors are called on the main thread.)
            if event.type == .scrollWheel, !isCommandScroll(event) { return event }
            nonisolated(unsafe) let event = event
            let handled = MainActor.assumeIsolated { handle(event) }
            return handled ? nil : event
        }
    }

    /// A scroll with ⌘ held (and no other modifier key).
    nonisolated static func isCommandScroll(_ event: NSEvent) -> Bool {
        event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command
    }

    /// Gives `event` to the zoom target under the pointer; true when it took it.
    static func handle(_ event: NSEvent) -> Bool {
        guard let window = event.window, let content = window.contentView else { return false }
        let point = content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow
        var view = content.hitTest(point)
        while let current = view {
            if let target = current as? ZoomTarget, let handled = target.zoomGesture(event) { return handled }
            view = current.superview
        }
        return false
    }

    /// How far a ⌘-scroll goes, positive for bigger: pushing away, on a
    /// trackpad or a wheel, whichever way scrolling goes in Settings.
    static func scrollAmount(_ event: NSEvent) -> CGFloat {
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        return event.isDirectionInvertedFromDevice ? -delta : delta
    }

    /// A pinch's magnification, or a ⌘-scroll's as a pinch would have it,
    /// for a view that zooms smoothly (a picture, a diagram).
    static func magnification(_ event: NSEvent) -> CGFloat {
        if event.type == .magnify { return event.magnification }
        let amount = scrollAmount(event)
        // A wheel's notch is a step of a quarter; a trackpad goes smoothly.
        return event.hasPreciseScrollingDeltas ? amount / 200 : (amount > 0 ? 0.25 : amount < 0 ? -0.2 : 0)
    }
}

/// The text size (Settings ▸ Text size, View ▸ Bigger Text and Smaller
/// Text), changed by a pinch or a ⌘-scroll over text.
enum TextZoom {
    /// The gesture under way: what it has added up towards the next step.
    private static var steps = ZoomSteps()

    /// Takes a pinch or a ⌘-scroll over text: the text size changes a step
    /// at a time as it goes.
    static func gesture(_ event: NSEvent) {
        if event.type == .magnify {
            pinch(event.magnification, began: event.phase == .began || event.phase == .mayBegin)
        } else {
            // (Momentum after the fingers lift doesn't zoom on.)
            guard event.momentumPhase == [] else { return }
            scroll(ZoomGestures.scrollAmount(event), precise: event.hasPreciseScrollingDeltas, began: event.phase == .began)
        }
    }

    /// A pinch's magnification; `began` for the gesture's first.
    static func pinch(_ magnification: CGFloat, began: Bool) {
        if began { steps.reset() }
        change(by: steps.pinch(magnification))
    }

    /// A ⌘-scroll's amount (`ZoomGestures.scrollAmount`), `precise` from a
    /// trackpad; `began` for the gesture's first.
    static func scroll(_ amount: CGFloat, precise: Bool, began: Bool) {
        if began { steps.reset() }
        change(by: steps.scroll(amount, precise: precise))
    }

    /// The text size `count` steps bigger (negative: smaller).
    static func change(by count: Int) {
        guard count != 0 else { return }
        let defaults = UserDefaults.standard
        var scale = defaults.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        for _ in 0..<abs(count) { scale = count > 0 ? Prefs.bigger(scale) : Prefs.smaller(scale) }
        guard scale != defaults.object(forKey: Prefs.textScaleKey) as? Double ?? 1 else { return }
        #if DEBUG || KIRI_SELFTEST
        // A test launch leaves the person's preferences as they are: its
        // text size is kept among the launch's arguments, where a setting
        // given on the command line lives.
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.textScaleKey, plist: scale); return }
        #endif
        defaults.set(scale, forKey: Prefs.textScaleKey)
    }
}

// MARK: Text

extension EditorContainerView: ZoomTarget {
    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

extension LargeFileView: ZoomTarget {
    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

/// A viewer asks the one it shows (`MediaContent.zoomGesture`).
extension ViewerContainer: ZoomTarget {
    func zoomGesture(_ event: NSEvent) -> Bool? { zoomHandler?(event) }
}
