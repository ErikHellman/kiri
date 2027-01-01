import AppKit
import KiriKit
import QuartzCore

// Code folding, for data files (`Language.folding`): the lines of an object,
// an array, a key or an element go out of sight and leave the line above
// them, with an arrow in the gutter and a badge at its end. The text itself
// doesn't change: the lines are only left out of the layout
// (`FoldedLines`), so saving, find, copy and undo work with all of it.
//
// Whatever moves the caret or an edit into folded lines (find, Go to Line,
// undo) opens them.

/// The folding of one tab's editor.
final class EditorFolding {
    private let model: EditorModel
    private weak var controller: EditorController?
    private var style: FoldStyle?
    /// What can be folded, found in the text of `regionsVersion`.
    private(set) var regions: [FoldRegion] = []
    private var regionsVersion = -1
    /// Bumped by every edit and every other text.
    private var version = 0
    private var search: Task<Void, Never>?
    /// A command that waits for the regions of a long text.
    private var waiting: (([FoldRegion]) -> Void)?
    /// The arrow keys are moving the caret (`KiriTextView.doCommand`).
    var movesByKey = false

    /// What is folded.
    private(set) var folded = FoldedText() {
        didSet {
            let delegate = folded.isEmpty ? nil : foldedLines
            guard let content = textView?.ownContent, content.delegate !== delegate else { return }
            content.delegate = delegate
        }
    }
    private let foldedLines = FoldedLines()
    /// For the layout: what it leaves out, if anything.
    var hiding: FoldedText? { folded.isEmpty ? nil : folded }

    /// Texts of more lines don't fold: with folds, TextKit's work for each key
    /// grows with the lines that it has seen (measured with -KiriFoldPerfTest).
    static let lineLimit = 10_000
    /// The same in UTF-16 units, for texts of very long lines.
    static let limit = 1_000_000
    #if DEBUG || KIRI_SELFTEST
    /// For the speed test, which measures beyond the limits.
    static var ignoresLimits = false
    #endif
    /// The text is above a limit, or was and is still near it.
    private var isTooLong = false

    /// A command searches a text up to this long at once, instead of when
    /// typing pauses.
    static let searchAtOnce = 300_000
    static let typingPause = 0.3

    init(model: EditorModel, controller: EditorController) {
        self.model = model
        self.controller = controller
        foldedLines.folding = self
    }

    deinit { search?.cancel() }

    private var textView: KiriTextView? { controller?.textView }
    private var lines: LineIndex { controller?.currentLineIndex ?? LineIndex() }

    /// Whether the text can fold: its format does, and it isn't too long.
    var isAvailable: Bool { style != nil && !isTooLong }

    /// A text that went above a limit has to go well below it before it folds
    /// again: typing at the limit doesn't turn folding on and off.
    private func checkLength() {
        #if DEBUG || KIRI_SELFTEST
        if Self.ignoresLimits { return isTooLong = false }
        #endif
        let part = isTooLong ? 0.95 : 1
        isTooLong = Double(lines.lineCount) > Double(Self.lineLimit) * part || Double(lines.length) > Double(Self.limit) * part
    }

    // MARK: The text

    /// Another text is about to take this one's place: nothing is folded in it.
    func textWillBeReplaced() {
        search?.cancel()
        waiting = nil
        folded.unfoldAll()
        regions = []
        version += 1
    }

    func textReplaced() {
        isTooLong = false
        checkLength()
        availabilityChanged()
        searchSoon(after: 0)
    }

    func setLanguage(_ language: Language) {
        guard language.folding != style else { return }
        unfoldAll()
        style = language.folding
        regions = []
        version += 1
        availabilityChanged()
        searchSoon(after: 0)
    }

    private func availabilityChanged() {
        let available = isAvailable
        if model.canFold != available { model.canFold = available }
        if controller?.gutter?.showsFolds != available {
            controller?.gutter?.showsFolds = available
            controller?.container?.updateGutterWidth()
        }
    }

    /// The text changed (`EditorController`'s storage delegate, before the
    /// layout hears of it).
    func edited(old: Range<Int>, newLength: Int, addsLine: Bool) {
        version += 1
        checkLength()
        if !folded.isEmpty {
            let before = folded.hidden
            if folded.textEdited(old: old, newLength: newLength, addsLine: addsLine) {
                // What the edit touches, where it is after the edit.
                let delta = newLength - old.count
                let opened = before.filter { $0.lowerBound - 1 <= old.upperBound && old.lowerBound <= $0.upperBound }.map { part in
                    let start = part.lowerBound > old.upperBound ? part.lowerBound + delta : min(part.lowerBound, old.lowerBound)
                    return start..<max(start, part.upperBound + delta)
                }
                // (Not in the middle of the edit.)
                DispatchQueue.main.async { [weak self] in self?.layOutAgain(opened) }
            }
        }
        if style != nil {
            availabilityChanged()
            // Too long now: nothing would be left to open the lines with.
            if !folded.isEmpty, !isAvailable {
                DispatchQueue.main.async { [weak self] in
                    guard let self, !self.isAvailable else { return }
                    self.unfoldAll()
                }
            }
            searchSoon(after: Self.typingPause)
        }
    }

    // MARK: What can be folded

    /// Looks for the regions off the main thread, once the text is left alone.
    private func searchSoon(after pause: Double) {
        search?.cancel()
        guard let style, isAvailable else {
            regions = []
            waiting = nil
            return
        }
        search = Task { [weak self] in
            if pause > 0 { try? await Task.sleep(for: .seconds(pause)) }
            // (A copy: the text can change while it is read.)
            guard let self, !Task.isCancelled, let text = self.textView?.textStorage?.string.copy() as? NSString else { return }
            let version = self.version
            let regions = await Self.find(in: text, style: style)
            guard !Task.isCancelled, version == self.version else { return }
            self.found(regions)
        }
    }

    @concurrent private nonisolated static func find(in text: sending NSString, style: FoldStyle) async -> [FoldRegion] {
        FoldRegion.find(in: text, style: style)
    }

    private func found(_ regions: [FoldRegion]) {
        self.regions = regions
        regionsVersion = version
        controller?.gutter?.needsDisplay = true
        let command = waiting
        waiting = nil
        command?(regions)
    }

    /// Does `command` with the regions of the text as it is now: at once,
    /// or for a long text that was just edited, when they are found.
    private func withRegions(_ command: @escaping ([FoldRegion]) -> Void) {
        guard let style, isAvailable, let text = textView?.textStorage?.string else { return }
        if regionsVersion != version, lines.length <= Self.searchAtOnce {
            search?.cancel()
            found(FoldRegion.find(in: text as NSString, style: style))
        }
        if regionsVersion == version {
            command(regions)
        } else {
            waiting = command
            searchSoon(after: 0)
        }
    }

    // MARK: Lines

    enum LineState { case open, folded }

    /// Whether `line` has an arrow, and which.
    func state(ofLine line: Int) -> LineState? {
        guard isAvailable, line < lines.lineCount else { return nil }
        if folded.fold(under: lines.range(ofLine: line)) != nil { return .folded }
        return FoldRegion.starting(on: line, in: regions) == nil ? nil : .open
    }

    private func isFolded(_ region: FoldRegion) -> Bool { folded.fold(under: lines.range(ofLine: region.line)) != nil }

    /// A click on the line's arrow, or on its badge.
    func toggle(line: Int) {
        if let fold = folded.fold(under: lines.range(ofLine: line)) {
            unfold(fold)
            return
        }
        withRegions { [weak self] regions in
            guard let region = FoldRegion.starting(on: line, in: regions) else { return }
            self?.fold(region)
        }
    }

    // MARK: Commands

    /// View ▸ Fold: what starts on the caret's line, or the smallest thing
    /// around it; again, the one around that.
    func foldAtCaret() {
        withRegions { [weak self] regions in
            guard let self, let caret = self.textView?.selectedRange().location else { return }
            guard let region = FoldRegion.toFold(at: self.lines.line(at: caret), in: regions, isFolded: self.isFolded) else {
                NSSound.beep()
                return
            }
            self.fold(region)
            self.controller?.scrollCaretIntoView()
        }
    }

    /// View ▸ Unfold: the caret's line.
    func unfoldAtCaret() {
        guard let caret = textView?.selectedRange().location,
              let fold = folded.fold(under: lines.range(ofLine: lines.line(at: caret))) else {
            NSSound.beep()
            return
        }
        unfold(fold)
    }

    /// View ▸ Fold All (`FoldRegion.toFoldAll`).
    func foldAll() {
        withRegions { [weak self] regions in
            guard let self else { return }
            let all = FoldRegion.toFoldAll(in: regions)
            guard !all.isEmpty else {
                NSSound.beep()
                return
            }
            self.keepingPlace { self.change { $0.fold(all, in: self.lines) } }
            self.announce("Folded all")
        }
    }

    /// View ▸ Unfold All.
    func unfoldAll() {
        guard !folded.isEmpty else { return }
        keepingPlace { change { $0.unfoldAll() } }
        announce("Unfolded all")
    }

    private func fold(_ region: FoldRegion) {
        change { $0.fold(region, in: lines) }
        announce("Folded \(region.hiddenLines == 1 ? "1 line" : "\(region.hiddenLines) lines")")
    }

    private func unfold(_ fold: FoldedText.Fold) {
        change { $0.unfold(fold) }
        announce("Unfolded")
    }

    /// Opens what hides some of `range`: something is about to be shown or
    /// selected there.
    func reveal(_ range: NSRange) {
        let range = range.location..<NSMaxRange(range)
        guard folded.hides(range) else { return }
        change { $0.reveal(range) }
    }

    /// Folds or unfolds, and lays out what came or went.
    private func change(_ change: (inout FoldedText) -> Void) {
        let before = folded.hidden
        change(&folded)
        guard folded.hidden != before else {
            controller?.gutter?.needsDisplay = true
            return
        }
        takeCaretOut()
        fade()
        layOutAgain(Self.difference(before, folded.hidden))
    }

    /// The parts that only one of the two hides (as the whole of it).
    private static func difference(_ a: [Range<Int>], _ b: [Range<Int>]) -> [Range<Int>] {
        Array(Set(a).symmetricDifference(b)).sorted { $0.lowerBound < $1.lowerBound }
    }

    /// The text ends with folded lines.
    private var hidesEnd: Bool { !folded.isEmpty && folded.hidden.last?.upperBound == textView?.textStorage?.length }

    /// The caret, or a selection that ends in folded lines, goes to the end
    /// of the line that stays.
    private func takeCaretOut() {
        guard let textView else { return }
        if textView.carets.several != nil { textView.carets.collapse() }
        let selection = textView.selectedRange()
        if selection.length == 0, hidesEnd, let last = folded.hidden.last, selection.location == last.upperBound {
            textView.setSelectedRange(NSRange(location: last.lowerBound - 1, length: 0))
            return
        }
        for place in Set([selection.location, NSMaxRange(selection)]) {
            guard let part = folded.hiddenPart(at: place), selection.length == 0 || place > part.lowerBound || place == selection.location
            else { continue }
            textView.setSelectedRange(NSRange(location: part.lowerBound - 1, length: 0))
            return
        }
    }

    /// Folding above or in what shows leaves the line at the top there, or
    /// the one that hides it.
    private func keepingPlace(_ change: () -> Void) {
        guard let controller, controller.pendingPosition == nil, var place = controller.currentPosition() else {
            change()
            return
        }
        change()
        guard !place.scrolledToTop else { return }
        let lines = lines
        if let part = folded.hiddenPart(at: lines.starts[place.topLine]) {
            place.topLine = lines.line(at: part.lowerBound - 1)
            place.topDelta = 0
        }
        controller.pendingPosition = place
        controller.applyPendingPosition()
    }

    // MARK: The caret

    /// The selection changed: what it is in opens, except for the arrow
    /// keys, which pass over it (`passing`).
    func selectionChanged() {
        guard !folded.isEmpty, let selection = textView?.selectedRange() else { return }
        let end = NSMaxRange(selection)
        // At the end of the text, after folded lines: no line is there that
        // could show the caret.
        if selection.length == 0, end > 0, hidesEnd, end == folded.hidden.last?.upperBound {
            reveal(NSRange(location: end - 1, length: 1))
            return
        }
        if folded.hiddenPart(at: selection.location) != nil { reveal(NSRange(location: selection.location, length: 0)) }
        // (A line selected as a whole ends where the folded lines start.)
        if selection.length > 0, let part = folded.hiddenPart(at: end), part.lowerBound < end { reveal(NSRange(location: end, length: 0)) }
    }

    /// Where the arrow keys go instead of into folded lines: the end of the
    /// line above them, or the start of the one below.
    func passing(from old: NSRange, to new: NSRange) -> NSRange {
        guard movesByKey, !folded.isEmpty else { return new }
        // The end that moves.
        let movesEnd = new.location == old.location && new.length != old.length
        let place = movesEnd ? NSMaxRange(new) : new.location
        guard let part = folded.hiddenPart(at: place) else { return new }
        let isForward = place > (movesEnd ? NSMaxRange(old) : old.location)
        let target = isForward ? part.upperBound : part.lowerBound - 1
        if new.length == 0 { return NSRange(location: target, length: 0) }
        let other = movesEnd ? new.location : NSMaxRange(new)
        return NSRange(location: min(target, other), length: abs(target - other))
    }

    // MARK: Drawing

    /// The lines in `parts` came or went.
    private func layOutAgain(_ parts: [Range<Int>]) {
        guard let textView else { return }
        textView.foldsChanged(in: parts)
        controller?.gutter?.needsDisplay = true
        controller?.container?.blameGutter.needsDisplay = true
        textView.foldBadges.setNeedsUpdate()
    }

    /// The text goes over to how it looks now, unless motion is off.
    private func fade() {
        guard let textView, textView.animation != .none, let layer = textView.layer else { return }
        let fade = CATransition()
        fade.type = .fade
        fade.duration = Honey.quick
        layer.add(fade, forKey: "fold")
    }

    private func announce(_ text: String) {
        guard let textView else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - The badges

/// "⋯" after each line that has folded lines below it. A click on one
/// opens them.
final class FoldBadges {
    private weak var textView: KiriTextView?
    private var layers: [CAShapeLayer] = []
    /// Where they are in the text view, with the line of each.
    private(set) var shown: [(line: Int, rect: NSRect)] = []
    private var scheduled = false

    static let size = NSSize(width: 22, height: 12)
    /// Between the end of the line and the badge.
    static let gap = 6.0

    init(textView: KiriTextView) {
        self.textView = textView
        textView.wantsLayer = true
    }

    /// Once for each turn of the run loop, after the layout.
    func setNeedsUpdate() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.update()
            }
        }
    }

    func update() {
        guard let textView, let host = textView.layer else { return }
        shown = []
        if let controller = textView.delegate as? EditorController, let folded = controller.folding?.folded, !folded.isEmpty,
           let visible = textView.visibleCharacters() {
            let lines = controller.currentLineIndex
            var at = visible.range.lowerBound
            while let part = folded.nextHiddenPart(from: at), part.lowerBound <= visible.range.upperBound {
                at = part.upperBound
                let end = part.lowerBound - 1
                guard end >= visible.range.lowerBound, let caret = textView.rects(for: end..<end, near: visible).last else { continue }
                // (Where the line ends. The caret can be in the middle there:
                // before the last word, if that is Hebrew in a line of code.)
                let ends = textView.visualLine(endingAt: end) ?? (caret.minX, caret.maxX)
                let x = controller.isRightToLeft(at: end) ? max(ends.left - Self.gap - Self.size.width, 2)
                    // (In sight also after a line that fills the width.)
                    : min(ends.right + Self.gap, max(textView.bounds.width - Self.size.width - 2, 0))
                shown.append((lines.line(at: end), NSRect(x: x, y: caret.midY - Self.size.height / 2, width: Self.size.width, height: Self.size.height)))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        while layers.count > shown.count { layers.removeLast().removeFromSuperlayer() }
        while layers.count < shown.count {
            let layer = CAShapeLayer()
            layer.cornerRadius = Self.size.height / 2
            layer.path = Self.dots
            layer.zPosition = 1
            EditorMarks.add(layer, to: host)
            layers.append(layer)
        }
        for (layer, badge) in zip(layers, shown) { layer.frame = badge.rect }
        updateColors()
        CATransaction.commit()
    }

    func updateColors() {
        guard let textView, !layers.isEmpty else { return }
        textView.effectiveAppearance.performAsCurrentDrawingAppearance {
            for layer in layers {
                layer.backgroundColor = NSColor.honey(Honey.accentSoft).cgColor
                layer.fillColor = NSColor.honey(Honey.accentInk).cgColor
            }
        }
    }

    private static let dots: CGPath = {
        let path = CGMutablePath()
        for i in -1...1 {
            path.addEllipse(in: CGRect(x: size.width / 2 + CGFloat(i) * 5 - 1.25, y: size.height / 2 - 1.25, width: 2.5, height: 2.5))
        }
        return path
    }()

    /// The line whose badge is at `point`, in the text view.
    func line(at point: NSPoint) -> Int? { shown.first { $0.rect.insetBy(dx: -2, dy: -3).contains(point) }?.line }
}

// MARK: - The arrows

extension LineNumberGutter {
    /// Room between the numbers and the marks of changed lines for the arrows.
    static let foldWidth = 14.0

    /// Where the arrows are.
    private var foldColumn: ClosedRange<CGFloat> { (bounds.width - Self.margin - Self.foldWidth + 3)...(bounds.width - 8) }

    /// The line whose arrow is at `point`.
    func foldLine(at point: NSPoint) -> Int? {
        guard showsFolds, foldColumn.contains(point.x), let line = line(at: point), folding?.state(ofLine: line) != nil else { return nil }
        return line
    }

    /// The arrow of each visible line that can be folded: always for one
    /// that is folded, for the others while the pointer is in the gutter.
    func drawFolds(_ line: Int, middle: CGFloat) {
        guard let state = folding?.state(ofLine: line), state == .folded || pointerIsInside else { return }
        let size = 3.5, x = (foldColumn.lowerBound + foldColumn.upperBound) / 2
        let arrow = NSBezierPath()
        switch state {
        case .open:
            arrow.move(to: NSPoint(x: x - size, y: middle - size / 2))
            arrow.line(to: NSPoint(x: x, y: middle + size / 2))
            arrow.line(to: NSPoint(x: x + size, y: middle - size / 2))
        case .folded:
            arrow.move(to: NSPoint(x: x - size / 2, y: middle - size))
            arrow.line(to: NSPoint(x: x + size / 2, y: middle))
            arrow.line(to: NSPoint(x: x - size / 2, y: middle + size))
        }
        arrow.lineWidth = 1.5
        arrow.lineCapStyle = .round
        arrow.lineJoinStyle = .round
        NSColor.honey(state == .folded || line == hoveredFold ? Honey.accentInk : Honey.gutter).setStroke()
        arrow.stroke()
    }
}
