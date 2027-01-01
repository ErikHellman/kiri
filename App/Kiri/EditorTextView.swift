import AppKit
import KiriKit
import os

// The editor: an NSTextView on TextKit 2, with a line-number gutter beside
// it, on the solid Honey surface. Nothing here touches `layoutManager`, which
// would silently switch the text view back to TextKit 1.

/// The text view: Honey caret, selection and current-line colors.
final class KiriTextView: NSTextView {
    /// Paints the caret's line. Off while there is a selection.
    var highlightsCurrentLine = true {
        didSet { if oldValue != highlightsCurrentLine { effects?.update() } }
    }
    /// Typing animations (caret, current line, bracket pulse), or nil.
    private(set) var effects: EditorEffects?
    private var keyObservers: [NSObjectProtocol] = []

    /// What find and Go to Line point out in the text, once either has.
    private(set) var marksIfLoaded: EditorMarks?
    var marks: EditorMarks {
        if let marksIfLoaded { return marksIfLoaded }
        let marks = EditorMarks(textView: self)
        marksIfLoaded = marks
        return marks
    }
    /// What is after the lines that have folded lines below them, once some have.
    private(set) var foldBadgesIfLoaded: FoldBadges?
    var foldBadges: FoldBadges {
        if let foldBadgesIfLoaded { return foldBadgesIfLoaded }
        let badges = FoldBadges(textView: self)
        foldBadgesIfLoaded = badges
        return badges
    }
    /// A blank screen is being filled (`fillBlankScreen`).
    var isFillingScreen = false
    var folding: EditorFolding? { (delegate as? EditorController)?.folding }
    /// The carets besides the selection, in multi-line editing.
    private(set) lazy var carets = EditorCarets(textView: self)
    /// How the editor animates now (`setAnimation`).
    private(set) var animation = EditorAnimation.none

    private var model: EditorModel? { (delegate as? EditorController)?.model }

    // MARK: Find

    // Find is Kiri's own bar (`FindBar`), so the standard find actions,
    // wherever they come from, go to it and never to AppKit's find bar or
    // find panel. (The two families of actions number theirs alike.)
    override func performFindPanelAction(_ sender: Any?) { performTextFinderAction(sender) }

    override func performTextFinderAction(_ sender: Any?) {
        guard let find = model?.find, let tag = (sender as? NSValidatedUserInterfaceItem)?.tag,
              let action = NSTextFinder.Action(rawValue: tag) else { return }
        switch action {
        case .showFindInterface: find.perform(.show)
        case .showReplaceInterface: find.perform(.showReplace)
        case .nextMatch: find.perform(.next)
        case .previousMatch: find.perform(.previous)
        case .setSearchString: find.perform(.useSelection)
        case .replace, .replaceAndFind: find.perform(.replace)
        case .replaceAll: find.perform(.replaceAll)
        case .hideReplaceInterface: find.perform(.hideReplace)
        case .hideFindInterface: find.perform(.close)
        default: break
        }
    }

    /// Escape in the editor closes the bar over it, as it does in the bar.
    /// With none open it does nothing. (NSTextView has no `cancelOperation`
    /// to call: that raises.)
    override func cancelOperation(_ sender: Any?) {
        if let changes = (delegate as? EditorController)?.gitChanges, changes.peek.isShown {
            changes.hidePeek()
        } else if let blame = (delegate as? EditorController)?.blame, blame.card.isShown {
            blame.hideCard()
        } else if let model, model.find.isOpen {
            model.find.close()
        } else if let model, model.palette.isOpen {
            model.palette.cancel()
        } else if let model, model.goToLine.isOpen {
            model.goToLine.cancel()
        } else if let model, model.ai.isOpen {
            model.ai.escape()
        } else if carets.isOn {
            carets.end()
        } else if let model, WhatsNew.shared.shows(in: model) {
            WhatsNew.shared.close()
        }
    }

    // MARK: Multi-line editing

    // With several carets a key is done at each of them (`EditorCarets`);
    // with one, NSTextView does all of it as ever.

    override func insertText(_ string: Any, replacementRange: NSRange) {
        let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
        if carets.insert(text, replacing: replacementRange) { return }
        super.insertText(string, replacementRange: replacementRange)
    }

    override func doCommand(by selector: Selector) {
        if carets.perform(selector) { return }
        folding?.movesByKey = NSStringFromSelector(selector).hasPrefix("move")
        super.doCommand(by: selector)
        folding?.movesByKey = false
    }

    /// Tab goes by the file's indentation. (⌥Tab types a tab character
    /// whatever that is: `insertTabIgnoringFieldEditor`.)
    override func insertTab(_ sender: Any?) {
        if (delegate as? EditorController)?.insertTab() != true { super.insertTab(sender) }
    }

    /// Return goes on with a Markdown list or quote. (⌥Return is a line
    /// break whatever it is in: `insertNewlineIgnoringFieldEditor`.)
    override func insertNewline(_ sender: Any?) {
        if (delegate as? EditorController)?.continueMarkup() != true { super.insertNewline(sender) }
    }

    /// Backspace takes a Markdown list marker away in one go.
    override func deleteBackward(_ sender: Any?) {
        if (delegate as? EditorController)?.deleteMarkup() != true { super.deleteBackward(sender) }
    }

    /// ⇧Tab: Shift Left, at every caret. An empty item of a Markdown list
    /// goes out of the one it is in.
    override func insertBacktab(_ sender: Any?) {
        guard let controller = delegate as? EditorController else { super.insertBacktab(sender); return }
        if !controller.outdentItem() { controller.shiftLines(right: false) }
    }

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        let show = { super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange) }
        if !carets.compose(show) { show() }
    }

    override func unmarkText() {
        if !carets.keepComposition() { super.unmarkText() }
    }

    /// What an input method was composing goes from the text.
    func clearMarkedText() {
        super.setMarkedText("", selectedRange: NSRange(location: 0, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        super.unmarkText()
    }

    override func breakUndoCoalescing() {
        super.breakUndoCoalescing()
        carets.breakRun()
    }

    override func copy(_ sender: Any?) { if !carets.copy() { super.copy(sender) } }
    override func cut(_ sender: Any?) { if !carets.cut() { super.cut(sender) } }
    override func paste(_ sender: Any?) {
        if carets.paste() || (delegate as? EditorController)?.pasteLink() == true { return }
        super.paste(sender)
    }
    override func pasteAsPlainText(_ sender: Any?) { if !carets.paste() { super.pasteAsPlainText(sender) } }
    override func delete(_ sender: Any?) { if !carets.deleteSelections() { super.delete(sender) } }
    override func uppercaseWord(_ sender: Any?) { if !carets.transform({ $0.uppercased() }) { super.uppercaseWord(sender) } }
    override func lowercaseWord(_ sender: Any?) { if !carets.transform({ $0.lowercased() }) { super.lowercaseWord(sender) } }
    override func capitalizeWord(_ sender: Any?) { if !carets.transform({ $0.capitalized }) { super.capitalizeWord(sender) } }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if carets.several != nil, let action = item.action,
           [#selector(copy(_:)), #selector(cut(_:)), #selector(delete(_:))].contains(action) { return carets.hasSelection }
        return super.validateUserInterfaceItem(item)
    }

    /// ⌃⇧-click adds a caret or takes one away, as in Xcode.
    private func isCaretClick(_ event: NSEvent) -> Bool {
        event.type == .leftMouseDown && event.modifierFlags.intersection([.control, .shift, .option, .command]) == [.control, .shift]
    }

    override func mouseDown(with event: NSEvent) {
        if isCaretClick(event) {
            window?.makeFirstResponder(self)
            carets.toggle(at: characterIndexForInsertion(at: convert(event.locationInWindow, from: nil)))
            return
        }
        if event.clickCount == 1, let line = foldBadgesIfLoaded?.line(at: convert(event.locationInWindow, from: nil)) {
            folding?.toggle(line: line)
            return
        }
        // (Also on the first caret itself, which changes no selection.)
        carets.collapse()
        super.mouseDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !isCaretClick(event) else { return nil }
        let menu = super.menu(for: event)
        // View ▸ Text Direction is for the whole text. AppKit's own menu
        // would change one paragraph, as a step of undo.
        menu?.items.removeAll { $0.submenu.map(Self.setsDirection) ?? false }
        return menu
    }

    private static func setsDirection(_ menu: NSMenu) -> Bool {
        menu.items.contains { $0.action == #selector(NSResponder.makeBaseWritingDirectionRightToLeft(_:)) }
    }

    // (A key binding can send them too.)
    override func makeBaseWritingDirectionNatural(_ sender: Any?) {}
    override func makeBaseWritingDirectionLeftToRight(_ sender: Any?) {}
    override func makeBaseWritingDirectionRightToLeft(_ sender: Any?) {}
    override func makeTextWritingDirectionNatural(_ sender: Any?) {}
    override func makeTextWritingDirectionLeftToRight(_ sender: Any?) {}
    override func makeTextWritingDirectionRightToLeft(_ sender: Any?) {}

    #if DEBUG || KIRI_SELFTEST
    /// The self-test's window isn't key, and its clicks are to count.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { Self.forceCaretActive || super.acceptsFirstMouse(for: event) }
    #endif

    /// The font of the text, to measure with. (`font` is the one of the
    /// first character, which can be in a larger heading.)
    var textFont: NSFont?

    /// How many letters wide a tab stop is, with the font as it is.
    var tabColumns: Int {
        let letter = ("0" as NSString).size(withAttributes: [.font: textFont ?? .monospacedSystemFont(ofSize: 13, weight: .regular)]).width
        return letter > 0 ? max(1, Int((tabStop / letter).rounded())) : 4
    }

    /// The distance between two tab stops.
    var tabStop: CGFloat { (defaultParagraphStyle ?? .default).tabStops.first?.location ?? 28 }

    // MARK: Drops

    // Files and folders dropped on the text open (`FileDrop`), as they do
    // anywhere else on the window; left to the text view, their paths
    // would be typed into the document. Anything else that is dragged
    // here (text) drops into the text as it always did.

    // Files go to the window, which knows which side of the editors they
    // are over (`DocumentNSWindow.dropSide`).

    private func carriesFiles(_ sender: any NSDraggingInfo) -> Bool { !FileDrop.urls(sender.draggingPasteboard).isEmpty }
    private var documentWindow: DocumentNSWindow? { window as? DocumentNSWindow }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard carriesFiles(sender) else { return super.draggingEntered(sender) }
        return documentWindow?.draggingEntered(sender) ?? FileDrop.operation(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard carriesFiles(sender) else { return super.draggingUpdated(sender) }
        return documentWindow?.draggingUpdated(sender) ?? FileDrop.operation(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        if let sender, carriesFiles(sender) {
            documentWindow?.draggingExited(sender)
            return
        }
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        carriesFiles(sender) ? !FileDrop.operation(sender).isEmpty : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard carriesFiles(sender), let window else { return super.performDragOperation(sender) }
        if let documentWindow { return documentWindow.performDragOperation(sender) }
        return FileDrop.perform(sender, in: window)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        if let sender, carriesFiles(sender) { return }
        super.concludeDragOperation(sender)
    }

    func setAnimation(_ mode: EditorAnimation) {
        animation = mode
        guard mode != (effects?.mode ?? .none) else { return }
        effects?.remove()
        effects = nil
        if mode == .none {
            insertionPointColor = .honey(Honey.caret)
        } else {
            effects = EditorEffects(textView: self, mode: mode)
            // The caret layer replaces the system caret.
            insertionPointColor = .clear
            effects?.update(animated: false)
        }
        carets.update()
        needsDisplay = true
    }

    /// Whether the caret should show: this view has focus in the key window.
    var isCaretActive: Bool {
        (window?.isKeyWindow == true || Self.forceCaretActive) && window?.firstResponder === self
    }
    /// Self-test pictures are taken while the window may not be key.
    static var forceCaretActive = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        keyObservers.forEach(NotificationCenter.default.removeObserver)
        keyObservers = []
        guard let window else { return }
        // Type right away in a new window or tab. In a folder window the
        // sidebar is the first thing that can take the keyboard, and
        // AppKit gives it to it: with a file showing, the editor takes
        // it from there, unless the sidebar was asked to have it (Space
        // on a row, which shows a file and stays in the sidebar).
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window else { return }
            let responder = window.firstResponder
            let nobody = responder === window || responder == nil
            let controller = self.delegate as? EditorController
            // (Told by the responder itself, a control of SwiftUI's and no
            // text field: the model hears of the sidebar's focus a turn later.)
            let sidebarByDefault = !(responder is NSText) && controller?.model.sidebarFocusRequest == 0
                && controller?.document?.place != nil
            guard nobody || sidebarByDefault else { return }
            // Only the editor of the tab with the keyboard: the other side
            // of a split window doesn't take it.
            if let tab = controller?.tab, let tabs = tab.window?.tabs, tabs.selectedTab !== tab { return }
            window.makeFirstResponder(self)
        }
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) {
                [weak self] _ in MainActor.assumeIsolated { self?.caretsMayHaveMoved() }
            })
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            model?.find.editorFocusChanged(hasFocus: true)
            model?.palette.editorTookKeyboard()
            (delegate as? EditorController)?.readEditorConfig()
        }
        caretsMayHaveMoved()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { model?.find.editorFocusChanged(hasFocus: false) }
        DispatchQueue.main.async { [weak self] in self?.caretsMayHaveMoved() }
        return ok
    }

    /// Draws the carets where they are, after something other than the
    /// person's typing moved them: at once.
    private func caretsMayHaveMoved() {
        effects?.update(animated: false)
        carets.update()
    }

    override func layout() {
        let top = visibleRect.minY
        super.layout()
        if hasFolded {
            if top >= 0 { stayBelowTop() }
            fillBlankScreen()
        }
        laidOutTop = visibleRect.minY
        (textLayoutManager as? EditorLayoutManager)?.followsScroller = false
        caretsMayHaveMoved()
        currentLineMayHaveMoved()
        marksIfLoaded?.setNeedsUpdate()
        foldBadgesIfLoaded?.setNeedsUpdate()
    }

    /// Holds the text: a view made with a text container doesn't keep the
    /// storage behind it.
    var ownContent: NSTextContentStorage?

    /// Something was folded in this text: `fillBlankScreen` looks after it,
    /// also when all is unfolded again.
    var hasFolded = false

    /// Where the text was scrolled to when it was last laid out.
    private var laidOutTop: CGFloat = 0

    /// Call when the person scrolls, before the text is laid out there.
    /// In a long text, or one with folded lines, a jump with the scroller to what is far off the
    /// screen (a drag of its knob is many of them) drops all layout:
    /// TextKit 2 keeps each piece that was on the screen, and finds its way
    /// between many pieces far apart only by walking through the text, for
    /// seconds. Nothing on the screen stays there in such a jump, so nothing
    /// is seen to move.
    ///
    /// Only with the scroller. A wheel or a gesture goes through the text
    /// and leaves no such pieces, and new estimates of the heights could
    /// take it back a little. A command that goes to a place laid it out to
    /// know where it is.
    func scrolledByHand() {
        guard let tlm = textLayoutManager as? EditorLayoutManager, (textStorage?.length ?? 0) > Self.longText || folding?.hiding != nil,
              let event = NSApp.currentEvent?.type, [.leftMouseDown, .leftMouseDragged, .leftMouseUp].contains(event) else { return }
        tlm.followsScroller = true
        if abs(visibleRect.minY - laidOutTop) > Self.farScroll * visibleRect.height { tlm.invalidateLayout(for: tlm.documentRange) }
    }

    /// A text up to this length (UTF-16 units) is laid out as TextKit does
    /// it, unless some of it is folded: the estimates then are far off, and
    /// TextKit walks through the text in a short one too.
    static let longText = 1024 * 1024
    /// A scroll of more than this many times the visible height is far.
    private static let farScroll: CGFloat = 2

    /// Whether the caret is in the text laid out for the viewport. Asked
    /// before the caret or its line is measured while the text scrolls: to
    /// measure text far away, TextKit 2 has to lay it out, and its real
    /// height instead of the estimated one moves the text on the screen.
    var caretIsNearViewport: Bool {
        guard let tlm = textLayoutManager, let caret = tlm.textSelections.first?.textRanges.first?.location else { return false }
        return tlm.isNearViewport(caret)
    }

    /// The current line as `drawBackground` last drew it.
    private var drawnLine: NSRect?

    /// Without typing animations the current line is part of the drawn
    /// background: it is drawn again when it comes near the viewport, or is
    /// somewhere else there.
    private func currentLineMayHaveMoved() {
        guard effects == nil, highlightsCurrentLine else { return }
        let line = caretIsNearViewport ? currentLineRect() : nil
        guard line != drawnLine else { return }
        for rect in [drawnLine, line].compactMap(\.self) { setNeedsDisplay(rect) }
        drawnLine = line
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        guard effects == nil, highlightsCurrentLine, caretIsNearViewport, let lineRect = currentLineRect(), lineRect.intersects(rect)
        else { return }
        NSColor.honey(Honey.currentLine).setFill()
        lineRect.fill()
    }

    /// The rect of the visual line holding the caret, full width.
    func currentLineRect() -> NSRect? {
        guard selectedRange().length == 0, let tlm = textLayoutManager,
              let caret = tlm.textSelections.first?.textRanges.first?.location else { return nil }
        let documentEnd = tlm.documentRange.endLocation
        var location = caret
        // At the very end the caret sits in the last fragment (or its extra line).
        if caret.compare(documentEnd) == .orderedSame, caret.compare(tlm.documentRange.location) != .orderedSame,
           let before = tlm.location(caret, offsetBy: -1) {
            location = before
        }
        guard let fragment = tlm.textLayoutFragment(for: location) else {
            // Empty document: one line at the top.
            let h = textFont.map { ceil($0.ascender - $0.descender + $0.leading) } ?? 16
            return NSRect(x: 0, y: textContainerOrigin.y, width: bounds.width, height: h)
        }
        let frame = fragment.layoutFragmentFrame
        let offsetInFragment = tlm.offset(from: fragment.rangeInElement.location, to: caret)
        let lines = fragment.textLineFragments
        var lineFragment = lines.last
        for line in lines {
            let r = line.characterRange
            if offsetInFragment >= r.location && offsetInFragment < r.location + r.length {
                lineFragment = line
                break
            }
        }
        guard let lineFragment else { return nil }
        let bounds = lineFragment.typographicBounds
        return NSRect(x: 0, y: frame.minY + bounds.minY + textContainerOrigin.y, width: self.bounds.width,
                      height: bounds.height)
    }

    override func setSelectedRanges(_ ranges: [NSValue], affinity: NSSelectionAffinity, stillSelecting: Bool) {
        if ranges != selectedRanges { carets.selectionSetOutside(ranges) }
        guard let effects else {
            let old = caretIsNearViewport ? currentLineRect() : nil
            super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
            if let old { setNeedsDisplay(old) }
            if let new = currentLineRect() { setNeedsDisplay(new) }
            return
        }
        super.setSelectedRanges(ranges, affinity: affinity, stillSelecting: stillSelecting)
        // After layout catches up with any edit that moved the caret.
        DispatchQueue.main.async { [weak self, weak effects] in
            guard self != nil else { return }
            effects?.update()
            if !stillSelecting { effects?.pulseMatchingBracket() }
        }
    }

    override func didChangeText() {
        super.didChangeText()
        if effects == nil { setNeedsDisplay(visibleRect) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effects?.updateColors()
        carets.updateColors()
        marksIfLoaded?.updateColors()
        foldBadgesIfLoaded?.updateColors()
        needsDisplay = true
    }

    /// Settings ▸ Appearance ▸ Theme changed: the colors are dynamic, but layers and the
    /// rendered text fragments hold the old ones until redrawn.
    func themeDidChange() {
        effects?.updateColors()
        carets.updateColors()
        marksIfLoaded?.updateColors()
        foldBadgesIfLoaded?.updateColors()
        if let tlm = textLayoutManager { tlm.invalidateLayout(for: tlm.documentRange) }
        needsDisplay = true
    }
}

/// The layout of the editor's text. In a long text that follows the
/// scroller, it stops a search that would hold up the main thread for seconds.
///
/// To know what to lay out, NSTextView asks for the layout of the one point
/// at the top of the screen. TextKit 2 may then lay out every paragraph from
/// the last one it knows above that point, even from the start of the text.
/// Stopped early, NSTextView goes by the estimated heights instead, as it
/// does for most far jumps.
nonisolated final class EditorLayoutManager: NSTextLayoutManager {
    /// From a scroll with the scroller in a long text to the end of its layout.
    var followsScroller = false

    /// How many more paragraphs the search may lay out. Nil: no limit.
    private var paragraphsLeft: Int?
    /// About 10 ms of work.
    private static let mostParagraphs = 500

    override func ensureLayout(for bounds: CGRect) {
        if followsScroller, bounds.width <= 1, bounds.height <= 1 { paragraphsLeft = Self.mostParagraphs }
        super.ensureLayout(for: bounds)
        paragraphsLeft = nil
    }

    override func enumerateTextLayoutFragments(from location: (any NSTextLocation)?, options: NSTextLayoutFragment.EnumerationOptions = [],
                                               using block: (NSTextLayoutFragment) -> Bool) -> (any NSTextLocation)? {
        guard paragraphsLeft != nil else { return super.enumerateTextLayoutFragments(from: location, options: options, using: block) }
        return super.enumerateTextLayoutFragments(from: location, options: options) { fragment in
            if let left = paragraphsLeft {
                guard left > 0 else { return false }
                paragraphsLeft = left - 1
            }
            return block(fragment)
        }
    }
}

/// Line numbers for the visible part of a TextKit 2 text view, and right
/// of them the arrows of folding (`EditorFolding`) and the marks of the
/// lines changed since the last commit (`EditorChanges`). Without the
/// numbers (`showsNumbers`), it is a narrow margin with the other two.
final class LineNumberGutter: NSView {
    weak var textView: KiriTextView?
    var lineIndex = LineIndex()
    var font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular) {
        didSet { invalidateIntrinsicContentSize(); needsDisplay = true }
    }
    var currentLine = 0 {
        didSet { if currentLine != oldValue { needsDisplay = true } }
    }
    /// The lines with a caret in multi-line editing: their numbers are honey.
    var caretLines: Set<Int> = [] {
        didSet { if caretLines != oldValue { needsDisplay = true } }
    }
    /// How the text differs from its last commit, for the marks.
    var changes: GitChanges? {
        didSet {
            guard changes != oldValue else { return }
            needsDisplay = true
            if hoveredChange != nil { hoveredChange = nil }
        }
    }
    /// The change whose peek shows, and the one under the pointer: their
    /// marks are wider.
    var peekChange: GitChange? {
        didSet { if peekChange != oldValue { needsDisplay = true } }
    }
    private(set) var hoveredChange: GitChange? {
        didSet {
            guard hoveredChange != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    /// The arrows of the lines that can be folded (`EditorFolding`).
    weak var folding: EditorFolding?
    /// The text is of a format that folds: there is room for the arrows.
    var showsFolds = false {
        didSet { if showsFolds != oldValue { needsDisplay = true } }
    }
    /// The numbers show (View ▸ Show Line Numbers).
    var showsNumbers = true {
        didSet { if showsNumbers != oldValue { needsDisplay = true } }
    }
    private(set) var pointerIsInside = false {
        didSet { if pointerIsInside != oldValue, showsFolds { needsDisplay = true } }
    }
    /// The line whose arrow is under the pointer.
    private(set) var hoveredFold: Int? {
        didSet {
            guard hoveredFold != oldValue else { return }
            needsDisplay = true
            window?.invalidateCursorRects(for: self)
        }
    }
    /// A change's line was clicked.
    var onChangeClicked: ((GitChange) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        let point = convert(event.locationInWindow, from: nil)
        pointerIsInside = true
        hoveredFold = foldLine(at: point)
        hoveredChange = hoveredFold == nil ? change(at: point) : nil
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerIsInside = true
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerIsInside = false
        hoveredFold = nil
        hoveredChange = nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let line = foldLine(at: point) {
            folding?.toggle(line: line)
            return
        }
        guard let change = change(at: point) else {
            super.mouseDown(with: event)
            return
        }
        onChangeClicked?(change)
    }

    override func resetCursorRects() {
        if hoveredChange != nil || hoveredFold != nil { addCursorRect(visibleRect, cursor: .pointingHand) }
    }

    /// The pointer moved because the text scrolled under it.
    func pointerLeft() {
        hoveredChange = nil
        hoveredFold = nil
    }

    /// Right of the numbers: a little room, and the marks of changed lines.
    /// All there is without the numbers, so that the text doesn't move when
    /// its first mark comes.
    static let margin = 12.0

    /// Wide enough for the largest line number, with room on both sides.
    var requiredWidth: CGFloat {
        guard showsNumbers else { return Self.margin + foldRoom }
        let digits = max(3, String(lineIndex.lineCount).count)
        let w = (String(repeating: "8", count: digits) as NSString).size(withAttributes: [.font: font]).width
        return ceil(w) + 22 + foldRoom
    }

    private var foldRoom: CGFloat { showsFolds ? Self.foldWidth : 0 }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView else { return }
        let numbersEnd = bounds.width - Self.margin - foldRoom
        if changes?.isEmpty == false { drawChanges(visibleRows(), dirtyRect: dirtyRect) }
        guard showsNumbers || showsFolds else { return }
        let muted: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.honey(Honey.gutter)]
        let current: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.honey(Honey.fg)]
        let withCaret: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.honey(Honey.accentInk)]
        textView.forEachVisibleLine(lineIndex: lineIndex) { line, top, height, baseline in
            if showsFolds { drawFolds(line, middle: top + height / 2) }
            guard showsNumbers else { return }
            let s = String(line + 1) as NSString
            let attrs = caretLines.contains(line) ? withCaret : line == currentLine ? current : muted
            let size = s.size(withAttributes: attrs)
            // Align baselines with the text.
            let y = top + baseline - font.ascender
            guard y + size.height >= dirtyRect.minY, y <= dirtyRect.maxY else { return }
            s.draw(at: NSPoint(x: numbersEnd - size.width, y: y), withAttributes: attrs)
        }
    }
}

extension KiriTextView {
    /// Each line whose first visual line shows: its 0-based number, and
    /// its top, height and baseline from the top of the visible area (in
    /// the coordinates of a flipped view beside the text, such as the
    /// gutter). Also the empty line after a final newline. Nothing while
    /// `lineIndex` doesn't match the text (mid-edit).
    func forEachVisibleLine(lineIndex: LineIndex,
                            _ body: (_ line: Int, _ top: CGFloat, _ height: CGFloat, _ baseline: CGFloat) -> Void) {
        guard let tlm = textLayoutManager, let scrollView = enclosingScrollView else { return }
        let visible = scrollView.contentView.bounds
        let originY = textContainerOrigin.y - visible.minY
        let string = self.string as NSString
        let length = string.length
        guard lineIndex.length == length else { return }
        let endsWithNewline = length > 0 && string.character(at: length - 1) == 0x0A

        if length == 0 {
            let f = textFont ?? NSFont.systemFont(ofSize: 13)
            body(0, originY, f.ascender - f.descender, f.ascender)
            return
        }

        // Start at the fragment at the top of the visible area.
        let topPoint = CGPoint(x: 0, y: max(0, visible.minY - textContainerOrigin.y))
        // (None there: the view is past the end of the text, for a moment.)
        guard let start = tlm.textLayoutFragment(for: topPoint)?.rangeInElement.location else { return }
        let bottom = visible.maxY - textContainerOrigin.y
        tlm.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
            let frame = fragment.layoutFragmentFrame
            if frame.minY > bottom { return false }
            let offset = tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.location)
            let line = lineIndex.line(at: offset)
            let lines = fragment.textLineFragments
            if let first = lines.first {
                let b = first.typographicBounds
                body(line, originY + frame.minY + b.minY, b.height, first.glyphOrigin.y)
            }
            // The empty line after a final newline is an extra line fragment.
            let fragmentEnd = tlm.offset(from: tlm.documentRange.location, to: fragment.rangeInElement.endLocation)
            if fragmentEnd >= length, endsWithNewline, lines.count > 1, let extra = lines.last,
               extra.characterRange.length == 0 {
                let b = extra.typographicBounds
                body(lineIndex.lineCount - 1, originY + frame.minY + b.minY, b.height, extra.glyphOrigin.y)
            }
            return true
        }
    }
}

/// The gutter and the scrolling text view side by side.
final class EditorContainerView: NSView {
    let scrollView = NSScrollView()
    let textView: KiriTextView
    let gutter = LineNumberGutter()
    /// Git blame, left of the line numbers (`EditorBlame`), while it shows.
    let blameGutter = BlameGutter()
    private var gutterWidth: NSLayoutConstraint!
    private var blameWidth: NSLayoutConstraint!
    var showsBlame = false {
        didSet {
            guard showsBlame != oldValue else { return }
            blameGutter.isHidden = !showsBlame
            updateBlameWidth()
        }
    }
    /// The line numbers show (View ▸ Show Line Numbers).
    var showsLineNumbers: Bool {
        get { gutter.showsNumbers }
        set {
            guard newValue != gutter.showsNumbers else { return }
            gutter.showsNumbers = newValue
            updateGutterWidth()
        }
    }
    nonisolated(unsafe) private var themeObserver: NSObjectProtocol?

    deinit { themeObserver.map(NotificationCenter.default.removeObserver) }

    override init(frame: NSRect) {
        // (As `usingTextLayoutManager: true` does, but with Kiri's own.)
        let content = NSTextContentStorage(), layout = EditorLayoutManager(), textContainer = NSTextContainer(size: .zero)
        layout.textContainer = textContainer
        content.addTextLayoutManager(layout)
        textView = KiriTextView(frame: .zero, textContainer: textContainer)
        textView.ownContent = content
        super.init(frame: frame)
        assert(textView.textLayoutManager != nil, "the editor must run on TextKit 2")

        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.borderType = .noBorder
        scrollView.automaticallyAdjustsContentInsets = false
        // Room for the floating status bar below the last line.
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 44, right: 0)

        textView.minSize = .zero
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        // A container is 10,000,000 points high unless told otherwise, some
        // 530,000 lines. TextKit 2 lays out all of a text taller than that,
        // for seconds, each time it needs its end (⌘↓, a key there).
        textView.textContainer?.size.height = .greatestFiniteMagnitude
        textView.textContainerInset = NSSize(width: 6, height: 14)
        textView.drawsBackground = false
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        // No `usesFindBar`: find is Kiri's own glass bar over the editor
        // (`FindBar`), which `KiriTextView` sends the find actions to.
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.isAutomaticLinkDetectionEnabled = false
        textView.isAutomaticDataDetectionEnabled = false
        textView.smartInsertDeleteEnabled = false
        textView.usesFontPanel = false
        textView.insertionPointColor = .honey(Honey.caret)
        textView.selectedTextAttributes = [.backgroundColor: NSColor.honey(Honey.selection)]
        textView.setAccessibilityLabel("Editor")
        scrollView.documentView = textView

        gutter.textView = textView
        blameGutter.textView = textView
        blameGutter.isHidden = true
        for v in [blameGutter, gutter, scrollView] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        gutterWidth = gutter.widthAnchor.constraint(equalToConstant: gutter.requiredWidth)
        blameWidth = blameGutter.widthAnchor.constraint(equalToConstant: 0)
        NSLayoutConstraint.activate([
            blameGutter.leadingAnchor.constraint(equalTo: leadingAnchor),
            blameGutter.topAnchor.constraint(equalTo: topAnchor),
            blameGutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            blameWidth,
            gutter.leadingAnchor.constraint(equalTo: blameGutter.trailingAnchor),
            gutter.topAnchor.constraint(equalTo: topAnchor),
            gutter.bottomAnchor.constraint(equalTo: bottomAnchor),
            gutterWidth,
            scrollView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.topAnchor.constraint(equalTo: topAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])

        themeObserver = NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated {
                self?.textView.themeDidChange()
                self?.gutter.needsDisplay = true
                self?.blameGutter.needsDisplay = true
            }
        }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification,
                                               object: scrollView.contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.frameDidChangeNotification,
                                               object: textView)
        NotificationCenter.default.addObserver(self, selector: #selector(liveScrolled), name: NSScrollView.didLiveScrollNotification,
                                               object: scrollView)
        #if DEBUG
        NotificationCenter.default.addObserver(forName: NSTextView.willSwitchToNSLayoutManagerNotification,
                                               object: textView, queue: nil) { _ in
            Logger(subsystem: "se.hellsoft.kiri", category: "editor").fault("Editor fell back to TextKit 1")
            assertionFailure("Editor fell back to TextKit 1")
        }
        #endif
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// Called when the visible part of the text changes.
    var onScroll: (() -> Void)?
    /// Called after a layout that left the editor in a window with a size.
    var onSized: (() -> Void)?
    /// Called while the person scrolls (a gesture, the wheel or a scroller),
    /// not when a command moves the text.
    var onLiveScroll: (() -> Void)?
    /// The pointer moved over the editor: where, from this view's bottom
    /// left corner, and this view's size.
    var onPointer: ((NSPoint, NSSize) -> Void)?
    private var pointerArea: NSTrackingArea?

    @objc private func liveScrolled() {
        textView.scrolledByHand()
        onLiveScroll?()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        pointerArea.map(removeTrackingArea)
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
                                  owner: self)
        addTrackingArea(area)
        pointerArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    /// `point` is in this view's coordinates.
    func pointerMoved(to point: NSPoint) {
        onPointer?(NSPoint(x: point.x, y: isFlipped ? bounds.height - point.y : point.y), bounds.size)
    }

    /// How wide the text view is when its lines don't wrap, if Kiri says so
    /// (`EditorController.updateUnwrappedWidth`): this, or the editor's
    /// width if that is more.
    var unwrappedWidth: CGFloat? {
        didSet {
            guard unwrappedWidth != oldValue else { return }
            textView.autoresizingMask = unwrappedWidth == nil ? [.width] : []
            fitUnwrappedWidth()
        }
    }

    /// The lines start at the right edge (right to left): one that doesn't
    /// wrap goes on to the left, out of sight.
    var startsAtRight = false {
        didSet {
            guard startsAtRight != oldValue else { return }
            scrolledFromRight = 0
            if startsAtRight { fitUnwrappedWidth() } else { scrollSideways(to: 0) }
        }
    }
    /// How far the text is scrolled from its right edge, with the widths
    /// that this was measured at: it stays so when one of them changes.
    private(set) var scrolledFromRight: CGFloat = 0
    private var widths = (text: CGFloat(0), visible: CGFloat(0))

    func fitUnwrappedWidth() {
        guard let unwrappedWidth else { return }
        let width = max(unwrappedWidth, scrollView.contentSize.width)
        // (The edge that the lines start from is the container's.)
        let container = startsAtRight ? width - 2 * textView.textContainerInset.width : nil
        if let container, let layout = textView.textContainer, layout.size.width != container { layout.size.width = container }
        if textView.frame.width != width { textView.setFrameSize(NSSize(width: width, height: textView.frame.height)) }
        guard startsAtRight else { return }
        widths = (width, scrollView.contentView.bounds.width)
        scrollSideways(to: max(0, widths.text - widths.visible - scrolledFromRight))
    }

    private func scrollSideways(to x: CGFloat) {
        let clip = scrollView.contentView
        guard clip.bounds.minX != x else { return }
        clip.scroll(to: NSPoint(x: x, y: clip.bounds.minY))
        scrollView.reflectScrolledClipView(clip)
    }

    /// The person or a command scrolled, and no width changed.
    private func noteScrolledSideways() {
        guard startsAtRight, unwrappedWidth != nil else { return }
        let clip = scrollView.contentView.bounds
        guard widths == (textView.frame.width, clip.width) else { return }
        scrolledFromRight = max(0, widths.text - clip.maxX)
    }

    /// Called around a layout that may give the text another width: before,
    /// it answers what puts the text back where it was, for after.
    var keepingPlace: (() -> (() -> Void)?)?

    override func layout() {
        updateBlameWidth()
        // (Lines wrap anew in another width: the same scroll offset is then
        // another part of the text.)
        let width = scrollView.frame.width
        let putBack = width > 0 && window != nil ? keepingPlace?() : nil
        super.layout()
        if let putBack, scrollView.frame.width != width {
            scrollView.layoutSubtreeIfNeeded()
            putBack()
        }
        if unwrappedWidth != nil {
            scrollView.layoutSubtreeIfNeeded()
            fitUnwrappedWidth()
        }
        guard onSized != nil, window != nil, bounds.height > 0 else { return }
        // (After this pass: the scroll view and the text in it take their
        // sizes from this view's in it.)
        DispatchQueue.main.async { [weak self] in self?.onSized?() }
    }

    @objc private func scrolled() {
        noteScrolledSideways()
        gutter.needsDisplay = true
        gutter.pointerLeft()
        if showsBlame {
            blameGutter.needsDisplay = true
            blameGutter.pointerLeft()
        }
        onScroll?()
    }

    /// Call after the line count or font changes.
    func updateGutterWidth() {
        let w = gutter.requiredWidth
        if gutterWidth.constant != w { gutterWidth.constant = w }
        gutter.needsDisplay = true
        updateBlameWidth()
    }

    /// The blame column's width: none while it is off, and a share of the
    /// editor's width that keeps room for the text (`BlameGutter.width`).
    func updateBlameWidth() {
        let w = showsBlame ? blameGutter.width(in: bounds.width) : 0
        if blameWidth.constant != w { blameWidth.constant = w }
        blameGutter.needsDisplay = true
    }
}

