import AppKit
import KiriKit

/// Sync Scrolling (View menu): a Markdown tab's text and the preview beside
/// it scroll together.
///
/// One side leads and the other follows: the one that the person scrolled
/// last. The one that follows never moves the other, so the two can't push
/// each other up and down. They tell each other a `ScrollPlace`: the line
/// at the top, with how far into it, and how far the end is.
///
/// Only the latest place counts. The text's goes out once it is laid out
/// there, and to the page one at a time (`MarkdownPreview.follow`), so a
/// fast wheel never makes a queue.
final class ScrollSync {
    private enum Side { case text, preview }

    private weak var tab: DocumentTab?
    private var leader = Side.text
    /// The text is being scrolled from here: it follows.
    private var movingText = false
    /// Where the text was put last to follow the preview, and when.
    private var followed: (place: ScrollPlace, at: ContinuousClock.Instant)?
    /// What the page was told last.
    private var told: ScrollPlace?
    /// The place of the text is to go to the page, or the page's to the text.
    private var telling = false
    private var asked: ScrollPlace?

    init(tab: DocumentTab) { self.tab = tab }

    /// View ▸ Sync Scrolling; on until it is turned off.
    static var isOn: Bool {
        #if DEBUG || KIRI_SELFTEST
        if let isOnForTests { return isOnForTests }
        #endif
        return UserDefaults.standard.object(forKey: Prefs.syncScrollingKey) as? Bool ?? true
    }

    #if DEBUG || KIRI_SELFTEST
    /// A self-test's own setting (the saved one stays as it is).
    static var isOnForTests: Bool?
    #endif

    /// The page that scrolls with the text now, if one does.
    private var page: MarkdownPreview? {
        guard Self.isOn, let tab, tab.previewsBeside, tab.previewKind == .markdown,
              let page = tab.markdownPreview, page.isReady else { return nil }
        return page
    }

    // MARK: The text leads

    /// What shows of the text changed: the person scrolled it (`byHand`),
    /// a command or the keyboard did, or it was laid out again.
    func textMoved(byHand: Bool) {
        guard !movingText, page != nil else { return }
        if byHand {
            leader = .text
        } else if leader == .preview, let followed, followed.at.duration(to: .now) < .milliseconds(500) {
            // The text comes to rest where it followed to.
            return
        }
        tellPage()
    }

    /// The person types: the preview follows the text from here on.
    func textEdited() { leader = .text }

    /// The preview opens beside the text, or its page is loaded anew: it
    /// goes to the text, and only then tells where it is scrolled.
    func pageStarts() {
        leader = .text
        told = nil
    }

    /// The page was filled, or Sync Scrolling may have been turned on.
    func pageChanged(filled: Bool) {
        guard leader == .text, page != nil else { return }
        if filled { told = nil }
        tellPage()
    }

    /// Once the text is laid out where it is scrolled to, which takes a
    /// moment after a long way.
    private func tellPage(tries: Int = 5) {
        guard !telling else { return }
        telling = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            telling = false
            guard let page, let controller = tab?.controller else { return }
            guard let place = controller.scrollPlace else {
                guard tries > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.01) { [weak self] in self?.tellPage(tries: tries - 1) }
                return
            }
            if leader == .preview {
                // Laid out again, the text can be a little off: not news.
                if let followed, abs(place.line - followed.place.line) <= 1 { return }
                leader = .text
            }
            guard place != told else { return }
            told = place
            page.follow(place, lines: controller.currentLineIndex.lineCount)
        }
    }

    // MARK: The preview leads

    /// The person scrolled the page to `place`.
    func pageMoved(to place: ScrollPlace) {
        guard page != nil else { return }
        leader = .preview
        told = nil
        let waits = asked != nil
        asked = place
        guard !waits else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, let place = asked else { return }
            asked = nil
            guard leader == .preview, page != nil, let controller = tab?.controller else { return }
            movingText = true
            controller.scroll(to: place)
            movingText = false
            followed = (place, .now)
        }
    }
}

extension EditorController {
    /// Where the text is scrolled to. Nil while the text at the top isn't
    /// laid out yet, or the editor has no size.
    var scrollPlace: ScrollPlace? {
        guard pendingPosition == nil, let textView, let scroll = textView.enclosingScrollView,
              let tlm = textView.textLayoutManager, scroll.contentView.bounds.height > 0,
              let visible = textView.visibleCharacters() else { return nil }
        let index = currentLineIndex
        guard index.length == (textView.string as NSString).length else { return nil }
        let (offset, end, height) = scrollRange(of: scroll, textView)
        let rest = ScrollPlace.rest(offset: offset, end: end, height: height)
        guard offset > 0 else { return ScrollPlace(line: 1, rest: rest) }
        guard let fragment = tlm.textLayoutFragment(for: CGPoint(x: 0, y: max(0, CGFloat(offset) - textView.textContainerOrigin.y + 0.5))),
              fragment.state == .layoutAvailable else { return nil }
        let line = index.line(at: visible.range.lowerBound + tlm.offset(from: visible.start, to: fragment.rangeInElement.location))
        let (top, bottom) = extent(of: fragment, line: line, in: textView)
        guard bottom > top else { return nil }
        // (Not quite the next line: that one has its own top.)
        return ScrollPlace(line: Double(line + 1) + min(max((offset - top) / (bottom - top), 0), 0.999), rest: rest)
    }

    /// Scrolls the text to `place`, the selection as it is.
    func scroll(to place: ScrollPlace) {
        guard let textView, let scroll = textView.enclosingScrollView, let tlm = textView.textLayoutManager,
              textView.window != nil, scroll.contentView.bounds.height > 0 else { return }
        pendingPosition = nil
        let index = currentLineIndex
        let length = (textView.string as NSString).length
        guard index.length == length, length > 0 else { return }
        let line = min(max(Int(place.line), 1), index.lineCount) - 1
        // (The empty line at the end is part of the one before it.)
        let start = min(index.starts[line], length - 1)
        if textView.visibleCharacters()?.range.contains(start) != true {
            // Let AppKit lay the line out, wherever it is.
            textView.scrollRangeToVisible(NSRange(location: start, length: 0))
            textView.layoutSubtreeIfNeeded()
            tlm.textViewportLayoutController.layoutViewport()
        }
        // (Measured from the viewport, never from the head of a possibly
        // huge document.)
        guard let visible = textView.visibleCharacters(),
              let location = tlm.location(visible.start, offsetBy: start - visible.range.lowerBound) else { return }
        // Near the end, the end counts too: its real place, not a guess.
        if place.rest < 1, length - start < 100_000,
           let tail = NSTextRange(location: location, end: tlm.documentRange.endLocation) {
            tlm.ensureLayout(for: tail)
        }
        guard let fragment = tlm.textLayoutFragment(for: location) else { return }
        let (top, bottom) = extent(of: fragment, line: line, in: textView)
        let clip = scroll.contentView
        let offset = place.offset(lineAt: top + (place.line - Double(line + 1)) * (bottom - top),
                                  end: scrollRange(of: scroll, textView).end)
        let y = CGFloat(offset) - scroll.contentInsets.top
        guard abs(y - clip.bounds.minY) >= 0.5 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
        scroll.reflectScrolledClipView(clip)
    }

    /// How far the text is scrolled below its top, the most it scrolls, and
    /// how much of it shows, clear of what floats over the top.
    private func scrollRange(of scroll: NSScrollView, _ textView: NSTextView) -> (offset: Double, end: Double, height: Double) {
        let clip = scroll.contentView.bounds, insets = scroll.contentInsets
        let end = textView.frame.height - clip.height + insets.bottom + insets.top
        return (Double(clip.minY + insets.top), max(0, Double(end)), Double(clip.height - insets.top))
    }

    /// The top and bottom of a line, from the top of the text view. The
    /// first line has the room above it.
    private func extent(of fragment: NSTextLayoutFragment, line: Int, in textView: NSTextView) -> (top: Double, bottom: Double) {
        let frame = fragment.layoutFragmentFrame.offsetBy(dx: 0, dy: textView.textContainerOrigin.y)
        return (line == 0 ? 0 : Double(frame.minY), Double(frame.maxY))
    }
}
