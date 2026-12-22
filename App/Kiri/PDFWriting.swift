import AppKit
import KiriKit
import PDFKit

/// Typing on a PDF's pages: a note's text in its card (`NoteCard`), a text
/// box's in its place on the page (`PageTextView`). What is typed goes into
/// the file as it is typed (`PDFTyping`); closing the card, or clicking
/// anywhere else, ends it.
extension PDFViewer {
    /// Text is being typed, or a card is open.
    var isWriting: Bool { card != nil || boxText != nil }

    // MARK: Opening

    /// Opens what there is to type or read in an annotation: a note's card,
    /// a text box's text, the note on a mark. False when there is nothing.
    @discardableResult
    func open(_ mark: PDFFile.Mark) -> Bool {
        if mark.annotation.type == "FreeText" { return edit(mark) }
        guard mark.annotation.type == "Text" || MarkKind(subtype: mark.annotation.type ?? "") != nil || !PDFFile.isBlank(mark.annotation.contents) else { return false }
        openCard(for: mark)
        return true
    }

    /// A new note around a point of the page.
    func addNote(at point: CGPoint, on page: PDFPage) {
        guard canAnnotate, let annotate = model?.annotate else { return }
        let middle = TurnedPage(page).shown(point)
        let note = NoteAnnotation.new(at: middle, color: NSColor(honeyRGB: annotate.color.value(with: .note)), on: page)
        let mark = PDFFile.Mark(page: page, annotation: note)
        annotate.toolUsed()
        finishWriting()
        file.beginTyping(in: mark, new: true)
        select(mark)
        openCard(for: mark, begun: true)
    }

    private func openCard(for mark: PDFFile.Mark, begun: Bool = false) {
        if !begun { finishWriting() }
        let annotation = mark.annotation, details = file.details(of: annotation, on: mark.page)
        let mine = canAnnotate && Self.canChange(annotation)
        let editable = mine && details.editable
        if mine { select(mark) }
        let isBox = annotation.type == "FreeText"
        // (What a text box says shows already.)
        let card = NoteCard(.init(author: annotation.type == "Text" ? annotation.userName : nil, text: isBox ? "" : annotation.contents ?? "",
                                  replies: details.replies, editable: editable,
                                  // (Why nothing in the file can be changed, the bar says.)
                                  reason: mine && !editable ? (isBox ? NoteCard.formattedBox : NoteCard.formatted) : nil))
        card.text.viewer = self
        card.onText = { [weak self] in self?.file.typed($0) }
        card.onSize = { [weak self] in self?.placeWriting() }
        self.card = card
        cardMark = mark
        container.addSubview(card)
        card.fadeIn()
        placeWriting()
        if editable, !begun { file.beginTyping(in: mark) }
        container.window?.makeFirstResponder(card.text)
        card.text.setSelectedRange(NSRange(location: (card.text.string as NSString).length, length: 0))
    }

    /// A new text box: `from` and `to` are where the mouse went down and was
    /// let go (as shown).
    func addTextBox(from: CGPoint, to: CGPoint, on page: PDFPage) {
        guard canAnnotate, let annotate = model?.annotate else { return }
        let style = annotate.textStyle, turned = TurnedPage(page), line = TextBoxLayout.lineHeight(style)
        let place = TextBoxPlace.new(from: from, to: to, lineHeight: line, on: turned)
        let frame = TextBoxPlace.frame(corner: place.corner, width: place.width, height: line.rounded(.up) + 2 * TextBoxPlace.padding, on: turned)
        let mark = PDFFile.Mark(page: page, annotation: TextBoxAnnotation.new(frame: frame, style: style, on: page))
        annotate.toolUsed()
        finishWriting()
        file.beginTyping(in: mark, new: true)
        write(in: mark)
    }

    /// Changes a text box's text where it is. One that would lose some of
    /// its look is left as it is, which a card beside it says.
    private func edit(_ mark: PDFFile.Mark) -> Bool {
        guard canAnnotate, Self.canChange(mark.annotation) else { return false }
        guard let copy = editableCopy(of: mark) else {
            openCard(for: mark)
            return true
        }
        finishWriting()
        file.beginTyping(in: PDFFile.Mark(page: mark.page, annotation: copy), replacing: mark)
        write(in: mark)
        return true
    }

    /// A text box to change in the place of this one; nil when that would
    /// lose something it has.
    func editableCopy(of mark: PDFFile.Mark) -> TextBoxAnnotation? {
        let details = file.details(of: mark.annotation, on: mark.page)
        return details.editable ? TextBoxAnnotation.copy(of: mark.annotation, details, on: mark.page) : nil
    }

    private func write(in mark: PDFFile.Mark) {
        guard let typing = file.typing, let box = typing.mark.annotation as? TextBoxAnnotation, let pages = pdfView.documentView else { return }
        select(typing.shown)
        let text = PageTextView(box: box, width: TurnedPage(mark.page).shown(box.bounds).width)
        text.viewer = self
        text.onText = { [weak self] in
            self?.file.typed($0)
            self?.placeWriting()
        }
        boxText = text
        pages.addSubview(text)
        overlay(of: mark.page)?.leaveOut(typing.shown.annotation)
        placeWriting()
        text.window?.makeFirstResponder(text)
        text.setSelectedRange(NSRange(location: (text.string as NSString).length, length: 0))
        #if DEBUG || KIRI_SELFTEST
        writtenForTests += 1
        #endif
    }

    // MARK: Where it is

    /// Puts the card beside its note, and the text over its box, as the
    /// pages scroll and zoom and the panel changes size.
    func placeWriting() {
        if let card, let cardMark {
            let last = Self.lines(of: cardMark.annotation).last ?? cardMark.annotation.bounds
            let seen = pdfView.convert(pdfView.convert(last, from: cardMark.page), to: container)
            let room = container.bounds.insetBy(dx: 12, dy: 12)
            let top = max(room.minY, topRoom), bottom = room.maxY - 32
            card.limit(to: CGSize(width: room.width, height: max(60, bottom - top)))
            let origin = NoteCardPlace.origin(size: card.frame.size, beside: seen,
                                              in: CGRect(x: room.minX, y: top, width: room.width, height: max(0, bottom - top)))
            card.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
        }
        if let boxText, let typing = file.typing, let pages = pdfView.documentView {
            let mark = typing.mark
            let place = pages.convert(pdfView.convert(mark.annotation.bounds, from: mark.page), from: pdfView)
            let size = TurnedPage(mark.page).shown(mark.annotation.bounds).size
            boxText.frame = NSRect(origin: place.origin, size: size)
            overlay(of: mark.page)?.select([mark.annotation.bounds])
        }
    }

    // MARK: Closing

    /// Ends the typing and closes the card. True when there was any.
    @discardableResult
    func finishWriting(focusPages: Bool = false) -> Bool {
        guard isWriting else { return false }
        file.endTyping()
        // (Nothing was typed in a card that is only read.)
        closeWriting()
        if focusPages { pdfView.window?.makeFirstResponder(pdfView) }
        return true
    }

    /// Takes the card, or the text on the page, away.
    func closeWriting() {
        let page = cardMark?.page ?? selectedMark?.page
        let views: [NSView] = [card, boxText].compactMap(\.self)
        guard !views.isEmpty else { return }
        card = nil
        cardMark = nil
        boxText = nil
        for view in views {
            if let window = view.window, let keys = window.firstResponder as? NSView, keys.isDescendant(of: view) { window.makeFirstResponder(pdfView) }
            view.removeFromSuperview()
        }
        for overlay in overlaysShown { overlay.leaveOut(nil) }
        if let page { overlay(of: page)?.annotationsChanged() }
        refreshSelection()
    }

    /// The keyboard went somewhere else.
    func writingLostKeyboard(_ view: PageTextView) {
        DispatchQueue.main.async { [weak self, weak view] in
            MainActor.assumeIsolated {
                guard let self, let view, self.isWriting, view === self.boxText || view === self.card?.text else { return }
                // (It came back: a menu, a sheet, the answers under the text.)
                if let keys = view.window?.firstResponder as? NSView, keys === view || self.card.map(keys.isDescendant) == true { return }
                self.finishWriting()
                Self.endStep()
            }
        }
    }

    /// Has an edit made outside of an event count at once: an undo step
    /// ends with the event it is made in, or else with the next one.
    static func endStep() {
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                             context: nil, subtype: 0, data1: 0, data2: 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }
}

/// Where text is typed on a page or in a card: plain text, with its own
/// undo, which Escape ends.
final class PageTextView: NSTextView {
    weak var viewer: PDFViewer?
    var onText: ((String) -> Void)?
    private let own = UndoManager()
    /// A text box's layout, whose text this is.
    private var layout: TextBoxLayout?
    /// Shows while it is empty.
    var placeholder: NSAttributedString? { didSet { needsDisplay = true } }

    /// Over a text box, laid out as it is.
    convenience init(box: TextBoxAnnotation, width: CGFloat) {
        let layout = box.layout(width: width)
        self.init(frame: NSRect(x: 0, y: 0, width: width, height: layout.height), textContainer: layout.container)
        self.layout = layout
        textContainerInset = NSSize(width: TextBoxPlace.padding, height: TextBoxPlace.padding)
        setUp()
        isHorizontallyResizable = false
        isVerticallyResizable = false
        restyle(box)
        setAccessibilityLabel("Text box")
    }

    /// In a card.
    convenience init(width: CGFloat) {
        let storage = NSTextStorage(), manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        self.init(frame: NSRect(x: 0, y: 0, width: width, height: 20), textContainer: container)
        cardStorage = storage
        setUp()
        isVerticallyResizable = true
        autoresizingMask = .width
        maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
    }

    /// (A text view doesn't keep the storage it was made over.)
    private var cardStorage: NSTextStorage?

    private func setUp() {
        isRichText = false
        importsGraphics = false
        usesFontPanel = false
        usesRuler = false
        allowsUndo = true
        drawsBackground = false
        isAutomaticLinkDetectionEnabled = false
        isAutomaticDataDetectionEnabled = false
    }

    /// The text box has another size or color.
    func restyle(_ box: TextBoxAnnotation) {
        let look = TextBoxLayout.attributes(box.style, box.textAlignment)
        textStorage?.setAttributes(look, range: NSRange(location: 0, length: textStorage?.length ?? 0))
        defaultParagraphStyle = look[.paragraphStyle] as? NSParagraphStyle
        typingAttributes = look
        insertionPointColor = look[.foregroundColor] as? NSColor ?? .black
        needsDisplay = true
    }

    override var undoManager: UndoManager? { own }

    override func didChangeText() {
        super.didChangeText()
        onText?(string)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if let placeholder, string.isEmpty { placeholder.draw(at: textContainerOrigin) }
    }

    override func cancelOperation(_ sender: Any?) { viewer?.finishWriting(focusPages: true) }
    // (Escape would offer words to complete.)
    override func complete(_ sender: Any?) { cancelOperation(sender) }

    override func resignFirstResponder() -> Bool {
        let gave = super.resignFirstResponder()
        if gave { viewer?.writingLostKeyboard(self) }
        return gave
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { viewer?.writingLostKeyboard(self) }
    }

    // Find is Kiri's own bar, over the pages.
    override func performFindPanelAction(_ sender: Any?) { viewer?.pdfView.performTextFinderAction(sender) }
    override func performTextFinderAction(_ sender: Any?) { viewer?.pdfView.performTextFinderAction(sender) }
}
