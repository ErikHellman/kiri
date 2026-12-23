import AppKit
import KiriKit

/// The scroller of a view that keeps its own scroll position (`LargeFileView`,
/// `HexView`): a knob over the right edge that shows while the view scrolls
/// and fades out, and that can be dragged. Rows are its unit.
final class OverlayScroller {
    /// Where the view is: the row at the top, the furthest that can be, and
    /// how many rows show.
    struct Position {
        var top: Double
        var maxTop: Double
        var visible: Double
    }

    private weak var view: NSView?
    /// Above the track, and the room for the status bar below it.
    private let topInset: CGFloat, bottomInset: CGFloat
    private var shown = false
    private var fade: Timer?
    private var dragging: (start: CGFloat, top: Double)?

    init(view: NSView, topInset: CGFloat, bottomInset: CGFloat) {
        self.view = view
        self.topInset = topInset
        self.bottomInset = bottomInset
    }

    var isDragging: Bool { dragging != nil }

    var track: CGRect {
        guard let bounds = view?.bounds else { return .zero }
        return CGRect(x: bounds.width - 12, y: topInset, width: 12, height: bounds.height - topInset - bottomInset)
    }

    private func knob(_ position: Position) -> CGRect? {
        guard position.maxTop > 0 else { return nil }
        let track = track
        let height = max(28, track.height * CGFloat(position.visible / (position.visible + position.maxTop)))
        let y = track.minY + (track.height - height) * CGFloat(position.top / position.maxTop)
        return CGRect(x: track.maxX - 9, y: y, width: 7, height: height)
    }

    func draw(_ position: Position) {
        guard shown, let knob = knob(position) else { return }
        NSColor.honey(Honey.gutter).withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: knob, xRadius: 3.5, yRadius: 3.5).fill()
    }

    /// It shows, and goes a moment after the last scroll.
    func show() {
        shown = true
        view?.needsDisplay = true
        fade?.invalidate()
        fade = Timer.scheduledTimer(withTimeInterval: 1.2, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.dragging == nil else { return }
                self.shown = false
                self.view?.needsDisplay = true
            }
        }
    }

    /// A press at `point`: nil when it isn't on the scroller, else the row
    /// that goes to the top (a press in the track pages there).
    func press(at point: NSPoint, _ position: Position) -> Double? {
        guard let knob = knob(position), track.contains(point) else { return nil }
        show()
        if knob.contains(point) {
            dragging = (point.y, position.top)
            return position.top
        }
        return position.top + (point.y < knob.minY ? -1 : 1) * position.visible
    }

    /// The pointer went to `point`: the row that goes to the top, while the
    /// knob is held.
    func drag(to point: NSPoint, _ position: Position) -> Double? {
        guard let dragging, let knob = knob(position) else { return nil }
        show()
        let room = track.height - knob.height
        return room > 0 ? dragging.top + Double((point.y - dragging.start) / room) * position.maxTop : position.top
    }

    func release() {
        guard dragging != nil else { return }
        dragging = nil
        show()
    }
}
