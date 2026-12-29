import AppKit
import KiriKit

/// Tells TextKit 2 which paragraphs not to lay out: the folded lines. The
/// text, its offsets and the selection keep all of them.
///
/// It is there only while something is folded. TextKit asks about each hidden
/// paragraph, some 3 ms for 1,000 of them: one reason for the limits
/// (`EditorFolding.lineLimit`). (A content storage that jumps over them is
/// faster. But with `enumerateTextElements` overridden, even if it only calls
/// super, TextKit can lose the height of a long text that isn't folded.)
nonisolated final class FoldedLines: NSObject, NSTextContentStorageDelegate {
    /// (Set once, and read on the main thread, where TextKit lays out.)
    nonisolated(unsafe) weak var folding: EditorFolding?

    func textContentManager(_ manager: NSTextContentManager, shouldEnumerate element: NSTextElement,
                            options: NSTextContentManager.EnumerationOptions) -> Bool {
        guard let folding, let range = element.elementRange else { return true }
        let start = manager.offset(from: manager.documentRange.location, to: range.location)
        return MainActor.assumeIsolated { folding.folded.hiddenPart(at: start) == nil }
    }
}

extension KiriTextView {
    /// The lines in `parts` came or went: they are laid out again when they
    /// show. (An attribute edit would do that too, but after one of all the
    /// text, TextKit needs seconds to find a place in it again.)
    func foldsChanged(in parts: [Range<Int>]) {
        guard !parts.isEmpty, let tlm = textLayoutManager else { return }
        let document = tlm.documentRange, length = textStorage?.length ?? 0
        if parts.count > Self.partsLaidOutAlone {
            tlm.invalidateLayout(for: document)
        } else {
            for part in parts {
                // (An edit since may have made the text shorter.)
                guard let start = tlm.location(document.location, offsetBy: min(part.lowerBound, length)),
                      let end = tlm.location(document.location, offsetBy: min(part.upperBound, length)),
                      let range = NSTextRange(location: start, end: end) else { continue }
                tlm.invalidateLayout(for: range)
            }
        }
        hasFolded = true
        needsLayout = true
    }

    /// With more parts, all of the text is cheaper.
    private static let partsLaidOutAlone = 100

    /// A layout that finds the text less high than it was estimated can scroll
    /// it down, with an empty band above the first line. (The person can too,
    /// for a moment: that starts before the layout.)
    func stayBelowTop() {
        guard visibleRect.minY < 0, let scroll = enclosingScrollView, scroll.contentView.bounds.minY < -scroll.contentInsets.top else { return }
        scroll.contentView.scroll(to: NSPoint(x: scroll.contentView.bounds.minX, y: -scroll.contentInsets.top))
        scroll.reflectScrolledClipView(scroll.contentView)
        textLayoutManager?.textViewportLayoutController.layoutViewport()
    }

    /// With folded lines, TextKit's estimate of where a place is can be so
    /// far off that a scroll shows an empty screen, or one with a gap: about
    /// one in a thousand scrolls to random places. All of the text is laid
    /// out then, once: it is short (`EditorFolding.limit`), and nothing is
    /// left to estimate. Called after each layout.
    func fillBlankScreen() {
        guard !isFillingScreen, let tlm = textLayoutManager, !screenIsFull else { return }
        isFillingScreen = true
        defer { isFillingScreen = false }
        let top = tlm.textViewportLayoutController.viewportRange.map { tlm.offset(from: tlm.documentRange.location, to: $0.location) }
        tlm.invalidateLayout(for: tlm.documentRange)
        tlm.ensureLayout(for: tlm.documentRange)
        tlm.textViewportLayoutController.layoutViewport()
        #if DEBUG || KIRI_SELFTEST
        Self.blankScreens.filled += 1
        #endif
        guard !screenIsFull else { return }
        // (Not inside of this layout: it scrolls.)
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.screenIsFull else { return }
            self.isFillingScreen = true
            defer { self.isFillingScreen = false }
            if let top { self.scrollToTop(top) }
            // The last way out: without folds this doesn't happen.
            guard !self.screenIsFull, self.folding?.hiding != nil else { return }
            #if DEBUG || KIRI_SELFTEST
            Self.blankScreens.unfolded += 1
            #endif
            self.folding?.unfoldAll()
        }
    }

    #if DEBUG || KIRI_SELFTEST
    /// For the self-test: how often a blank screen was laid out again, and
    /// how often all was unfolded for one.
    static var blankScreens = (filled: 0, unfolded: 0)
    #endif

    /// Whether what was laid out for the viewport covers all of the visible
    /// area, as far as there is text. It measures nothing.
    var screenIsFull: Bool {
        guard let tlm = textLayoutManager, let length = textStorage?.length, length > 0 else { return true }
        let visible = visibleRect.offsetBy(dx: 0, dy: -textContainerOrigin.y)
        guard visible.height > 0 else { return true }
        guard let viewport = tlm.textViewportLayoutController.viewportRange else { return window?.occlusionState.contains(.visible) != true }
        // (After a key it can be only the caret's place, with all in place.)
        guard !viewport.isEmpty else { return true }
        var top: CGFloat?, bottom: CGFloat = 0, reachesEnd = false
        tlm.enumerateTextLayoutFragments(from: viewport.location, options: []) { fragment in
            let frame = fragment.layoutFragmentFrame
            top = top ?? frame.minY
            // (A gap, or lines on top of each other.)
            if bottom > 0, abs(frame.minY - bottom) > 1 { return false }
            bottom = frame.maxY
            let end = fragment.rangeInElement.endLocation
            reachesEnd = tlm.offset(from: end, to: tlm.documentRange.endLocation) == 0
            return bottom < visible.maxY && end.compare(viewport.endLocation) == .orderedAscending
        }
        guard let top else { return false }
        // (Folded lines can go to the end of the text.)
        if !reachesEnd, let last = folding?.hiding?.hidden.last, last.upperBound == length,
           let place = tlm.location(tlm.documentRange.location, offsetBy: last.lowerBound) {
            reachesEnd = viewport.endLocation.compare(place) != .orderedAscending
        }
        return top <= max(visible.minY, 0) + 1 && (reachesEnd || bottom >= visible.maxY - 1)
    }

    /// Scrolls the line at `offset` to the top of what shows.
    private func scrollToTop(_ offset: Int) {
        guard let clip = enclosingScrollView?.contentView, let tlm = textLayoutManager else { return }
        scrollRangeToVisible(NSRange(location: min(offset, textStorage?.length ?? 0), length: 0))
        tlm.textViewportLayoutController.layoutViewport()
        guard let place = tlm.location(tlm.documentRange.location, offsetBy: offset), tlm.isNearViewport(place),
              let fragment = tlm.textLayoutFragment(for: place) else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: fragment.layoutFragmentFrame.minY + textContainerOrigin.y))
        enclosingScrollView?.reflectScrolledClipView(clip)
        tlm.textViewportLayoutController.layoutViewport()
    }
}
