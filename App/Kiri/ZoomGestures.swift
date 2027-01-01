import AppKit
import KiriKit
import os

/// A view that zooms what it shows with a pinch or a scroll with ⌘ held
/// (`ZoomGestures`).
protocol ZoomTarget: NSView {
    /// `event`, a pinch (`.magnify`) or a ⌘-scroll, is over this view.
    /// True: it is done with; false: it goes on to the view under the
    /// pointer as usual; nil: not this view's, so the view around it is
    /// asked.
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
        let hit = content.hitTest(point)
        var view = hit
        while let current = view {
            if let target = current as? ZoomTarget, let handled = target.zoomGesture(event) {
                log.debug("\(event.type == .magnify ? "pinch" : "⌘-scroll", privacy: .public) over \(String(describing: hit.map { type(of: $0) }), privacy: .public): \(String(describing: type(of: target)), privacy: .public) \(handled ? "took it" : "passed it on", privacy: .public)")
                return handled
            }
            view = current.superview
        }
        log.debug("\(event.type == .magnify ? "pinch" : "⌘-scroll", privacy: .public) over \(String(describing: hit.map { type(of: $0) }), privacy: .public): no zoom target")
        return false
    }

    /// What each gesture went to (Console, subsystem se.hellsoft.kiri, category zoom).
    private static let log = Logger(subsystem: "se.hellsoft.kiri", category: "zoom")

    /// How far a ⌘-scroll goes, positive for bigger: pushing away, on a
    /// trackpad or a wheel, whichever way scrolling goes in Settings. None
    /// for a pinch (whose scrolling deltas AppKit refuses with an
    /// exception, which drops the event).
    static func scrollAmount(_ event: NSEvent) -> CGFloat {
        guard event.type == .scrollWheel else { return 0 }
        let delta = abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) ? event.scrollingDeltaY : event.scrollingDeltaX
        return event.isDirectionInvertedFromDevice ? -delta : delta
    }

    /// A trackpad's scrolling going on by itself after the fingers lift:
    /// it doesn't zoom on (and doesn't scroll, ⌘ still held).
    static func isMomentum(_ event: NSEvent) -> Bool {
        event.type == .scrollWheel && event.momentumPhase != []
    }

    /// A pinch's magnification, or a ⌘-scroll's as a pinch would have it,
    /// for a view that zooms smoothly (a picture, a diagram).
    static func magnification(_ event: NSEvent) -> CGFloat {
        if event.type == .magnify { return event.magnification }
        let amount = scrollAmount(event)
        // A wheel's notch is 10%; a trackpad goes smoothly.
        return event.hasPreciseScrollingDeltas ? amount / 200 : (amount > 0 ? 0.1 : amount < 0 ? -0.0909 : 0)
    }
}

/// The text size (Settings ▸ Editor ▸ Text size, View ▸ Bigger Text and Smaller
/// Text), changed smoothly by a pinch or a ⌘-scroll over text: the size
/// follows the fingers (`TextZoomScale`), shown at most once a frame, and
/// is rounded as the gesture ends.
enum TextZoom {
    /// The size while a gesture goes on, ahead of what the views show.
    private static var live: Double?
    /// A write of `live` is waiting for the next frame.
    private static var writeScheduled = false

    /// Takes a pinch or a ⌘-scroll over text.
    static func gesture(_ event: NSEvent) {
        if event.type == .magnify {
            pinch(event.magnification, phase: event.phase)
        } else {
            guard !ZoomGestures.isMomentum(event) else { return }
            scroll(ZoomGestures.scrollAmount(event), precise: event.hasPreciseScrollingDeltas, phase: event.phase)
        }
    }

    /// A pinch's magnification, in its `phase`.
    static func pinch(_ magnification: CGFloat, phase: NSEvent.Phase) {
        if phase.contains(.began) || phase.contains(.mayBegin) { live = nil }
        let scale = TextZoomScale.pinched(current, by: Double(magnification))
        set(scale, ended: phase.contains(.ended) || phase.contains(.cancelled))
    }

    /// A ⌘-scroll's amount (`ZoomGestures.scrollAmount`), `precise` from a
    /// trackpad, in its `phase` (none for a mouse wheel's, each notch its own).
    static func scroll(_ amount: CGFloat, precise: Bool, phase: NSEvent.Phase) {
        if phase.contains(.began) { live = nil }
        let scale = TextZoomScale.scrolled(current, by: Double(amount), precise: precise)
        set(scale, ended: phase == [] || phase.contains(.ended) || phase.contains(.cancelled))
    }

    private static var saved: Double { UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1 }
    private static var current: Double { live ?? saved }

    private static func set(_ scale: Double, ended: Bool) {
        if ended {
            live = nil
            write(TextZoomScale.settled(scale))
            return
        }
        live = scale
        guard !writeScheduled else { return }
        writeScheduled = true
        // About once a frame: each change lays the text out again.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0 / 60) {
            MainActor.assumeIsolated {
                writeScheduled = false
                if let live { write((live * 1000).rounded() / 1000) }
            }
        }
    }

    private static func write(_ scale: Double) {
        guard scale != saved else { return }
        #if DEBUG || KIRI_SELFTEST
        // A test launch leaves the person's preferences as they are: its
        // text size is kept among the launch's arguments, where a setting
        // given on the command line lives.
        if SelfTest.isTestLaunch { SelfTest.setArgument(Prefs.textScaleKey, plist: scale); return }
        #endif
        UserDefaults.standard.set(scale, forKey: Prefs.textScaleKey)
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
