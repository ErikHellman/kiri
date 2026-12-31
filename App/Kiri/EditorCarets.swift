import AppKit
import KiriKit

/// Multi-line editing (Edit ▸ Multi-Line Editing, Add Caret Above and
/// Below): several carets in one editor, and every key at each of them.
///
/// NSTextView keeps at most one empty selection, so the first caret stays
/// the text view's own selection, which the status bar, git blame, find and
/// the rest go by, and the others are kept here (`MultiCaret`, which also
/// works out what a key does). While there are others, `KiriTextView` hands
/// the keys to `insert` and `perform` instead of to NSTextView; anything
/// else that moves the selection (a click, find, Go to Line) leaves the
/// first caret alone.
final class EditorCarets {
    private weak var textView: KiriTextView?
    /// The carets, the text view's own first. Nil with only that one.
    private(set) var several: MultiCaret?
    /// The mode is on: ⇧↑ and ⇧↓ add carets, and the status bar says so.
    private(set) var isOn = false
    /// It was turned on by itself (⌃⌘M), and stays on with one caret. Turned
    /// on by adding a caret it ends with the others.
    private var deliberate = false
    /// The text and the selection are being changed from here.
    private var applying = false
    /// An input method is composing at the first caret.
    private var composing = false
    /// The typing (or deleting) the next key goes on with, as one undo.
    private var run: Step?
    private var layers: CaretLayers?
    /// Where copy and paste go (a test has its own).
    var board = NSPasteboard.general

    init(textView: KiriTextView) { self.textView = textView }

    private var controller: EditorController? { textView?.delegate as? EditorController }

    private var document: MultiCaret.Document? {
        guard let textView, let controller, let storage = textView.textStorage else { return nil }
        let lines = controller.currentLineIndex
        guard lines.length == storage.length else { return nil }
        return MultiCaret.Document(text: storage.string as NSString, lines: lines, tabWidth: textView.tabColumns)
    }

    /// Every caret, also when there is only the text view's.
    private func current() -> MultiCaret? {
        if let several { return several }
        guard let range = textView?.selectedRange() else { return nil }
        return MultiCaret(anchor: range.location, head: NSMaxRange(range))
    }

    // MARK: The mode

    /// ⌃⌘M.
    func toggleMode() {
        if isOn {
            end()
        } else {
            isOn = true
            deliberate = true
            changed()
        }
    }

    /// The mode off and the first caret alone, in sight (⎋, ⌃⌘M, the status
    /// bar).
    func end() {
        guard isOn else { return }
        let hadOthers = several != nil
        leave()
        if hadOthers, let textView { textView.scrollRangeToVisible(textView.selectedRange()) }
    }

    /// The mode off, where the editor is (its text shows no more).
    func leave() {
        endComposition()
        deliberate = false
        isOn = false
        several = nil
        run = nil
        changed()
    }

    /// Back to the first caret: find, the palette or Go to Line opened, or
    /// something moved the selection. A mode turned on by ⌃⌘M stays on.
    func collapse() {
        endComposition()
        run = nil
        guard several != nil else { return }
        several = nil
        isOn = deliberate
        changed()
    }

    /// ⌃⇧↑ and ⌃⇧↓, and ⇧↑ and ⇧↓ in the mode.
    func add(_ step: MultiCaret.Step) {
        guard let document, var carets = current(), textView?.hasMarkedText() == false, carets.add(step, in: document) else { return }
        isOn = true
        take(carets)
    }

    /// ⌃⇧-click.
    func toggle(at offset: Int) {
        guard let before = current() else { return }
        var carets = before
        carets.toggle(at: offset)
        guard carets != before else { return }
        isOn = true
        take(carets, revealing: false)
    }

    // MARK: Keys

    /// What NSTextView's key bindings call: true when it was done here.
    func perform(_ selector: Selector) -> Bool {
        guard isOn else { return false }
        switch selector {
        case #selector(NSResponder.moveUpAndModifySelection(_:)): add(.above); return true
        case #selector(NSResponder.moveDownAndModifySelection(_:)): add(.below); return true
        default: break
        }
        guard several != nil else { return false }
        if let key = Self.keys[selector] {
            press(key)
            return true
        }
        return false
    }

    private enum Key {
        case text(String)
        case newline
        case tab
        case move(MultiCaret.Move, extending: Bool = false)
        case moveWord(forward: Bool, extending: Bool = false)
        case delete(forward: Bool)
        case deleteWord(forward: Bool)
        case deleteLine(toEnd: Bool)
    }

    private static let keys: [Selector: Key] = [
        #selector(NSResponder.insertNewline(_:)): .newline,
        #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)): .text("\n"),
        #selector(NSResponder.insertLineBreak(_:)): .text("\n"),
        #selector(NSResponder.insertTab(_:)): .tab,
        #selector(NSResponder.insertTabIgnoringFieldEditor(_:)): .text("\t"),
        #selector(NSResponder.moveLeft(_:)): .move(.left),
        #selector(NSResponder.moveBackward(_:)): .move(.left),
        #selector(NSResponder.moveRight(_:)): .move(.right),
        #selector(NSResponder.moveForward(_:)): .move(.right),
        #selector(NSResponder.moveUp(_:)): .move(.up),
        #selector(NSResponder.moveDown(_:)): .move(.down),
        #selector(NSResponder.moveToLeftEndOfLine(_:)): .move(.lineStart),
        #selector(NSResponder.moveToBeginningOfLine(_:)): .move(.lineStart),
        #selector(NSResponder.moveToBeginningOfParagraph(_:)): .move(.lineStart),
        #selector(NSResponder.moveToRightEndOfLine(_:)): .move(.lineEnd),
        #selector(NSResponder.moveToEndOfLine(_:)): .move(.lineEnd),
        #selector(NSResponder.moveToEndOfParagraph(_:)): .move(.lineEnd),
        #selector(NSResponder.moveWordLeft(_:)): .moveWord(forward: false),
        #selector(NSResponder.moveWordBackward(_:)): .moveWord(forward: false),
        #selector(NSResponder.moveWordRight(_:)): .moveWord(forward: true),
        #selector(NSResponder.moveWordForward(_:)): .moveWord(forward: true),
        #selector(NSResponder.moveLeftAndModifySelection(_:)): .move(.left, extending: true),
        #selector(NSResponder.moveBackwardAndModifySelection(_:)): .move(.left, extending: true),
        #selector(NSResponder.moveRightAndModifySelection(_:)): .move(.right, extending: true),
        #selector(NSResponder.moveForwardAndModifySelection(_:)): .move(.right, extending: true),
        #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)): .move(.lineStart, extending: true),
        #selector(NSResponder.moveToBeginningOfLineAndModifySelection(_:)): .move(.lineStart, extending: true),
        #selector(NSResponder.moveToBeginningOfParagraphAndModifySelection(_:)): .move(.lineStart, extending: true),
        #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)): .move(.lineEnd, extending: true),
        #selector(NSResponder.moveToEndOfLineAndModifySelection(_:)): .move(.lineEnd, extending: true),
        #selector(NSResponder.moveToEndOfParagraphAndModifySelection(_:)): .move(.lineEnd, extending: true),
        #selector(NSResponder.moveWordLeftAndModifySelection(_:)): .moveWord(forward: false, extending: true),
        #selector(NSResponder.moveWordBackwardAndModifySelection(_:)): .moveWord(forward: false, extending: true),
        #selector(NSResponder.moveWordRightAndModifySelection(_:)): .moveWord(forward: true, extending: true),
        #selector(NSResponder.moveWordForwardAndModifySelection(_:)): .moveWord(forward: true, extending: true),
        #selector(NSResponder.deleteBackward(_:)): .delete(forward: false),
        #selector(NSResponder.deleteBackwardByDecomposingPreviousCharacter(_:)): .delete(forward: false),
        #selector(NSResponder.deleteForward(_:)): .delete(forward: true),
        #selector(NSResponder.deleteWordBackward(_:)): .deleteWord(forward: false),
        #selector(NSResponder.deleteWordForward(_:)): .deleteWord(forward: true),
        #selector(NSResponder.deleteToBeginningOfLine(_:)): .deleteLine(toEnd: false),
        #selector(NSResponder.deleteToBeginningOfParagraph(_:)): .deleteLine(toEnd: false),
        #selector(NSResponder.deleteToEndOfLine(_:)): .deleteLine(toEnd: true),
        #selector(NSResponder.deleteToEndOfParagraph(_:)): .deleteLine(toEnd: true),
    ]

    private func press(_ key: Key) {
        guard let document, var carets = several else { return }
        switch key {
        case .text(let text):
            make(carets.replacing(with: [text]), .typing)
        case .newline:
            let markdown = controller?.markdown
            make(carets.replacing { markdown?.newline(replacing: $0.range) ?? TextEdit($0.range, "\n") }, .typing)
        case .tab:
            if nestItems(deeper: true) { return }
            guard let indent = controller?.indent else { return }
            if carets.tabIndentsLines(in: document) {
                make(carets.shifting(right: true, indent: indent, in: document), .other("Shift Right"))
            } else {
                make(carets.tabbing(indent: indent, in: document), .typing)
            }
            controller?.didIndent(with: indent)
        case .move(let move, let extending):
            run = nil
            carets.move(move, extending: extending, in: document)
            take(carets)
        case .moveWord(let forward, let extending):
            run = nil
            carets.move(extending: extending) { word(from: $0, forward: forward) }
            take(carets)
        case .delete(let forward):
            let markdown = forward ? nil : controller?.markdown
            make(carets.deleting {
                forward ? $0.head..<document.after($0.head) : markdown?.markup(before: $0.head) ?? document.before($0.head)..<$0.head
            }, .deleting)
        case .deleteWord(let forward):
            make(carets.deleting {
                let to = word(from: $0.head, forward: forward)
                return min(to, $0.head)..<max(to, $0.head)
            }, .other("Delete"))
        case .deleteLine(let toEnd):
            make(carets.deleting {
                let line = document.lines.range(ofLine: document.lines.line(at: $0.head))
                return toEnd ? $0.head..<line.upperBound : line.lowerBound..<$0.head
            }, .other("Delete"))
        }
    }

    /// Tab and ⇧Tab with every caret in an item of a Markdown list that has
    /// no text: each goes a level in or out. False when they are not, or
    /// (⇧Tab) none of them is in another item.
    func nestItems(deeper: Bool) -> Bool {
        guard let carets = several, let controller, let markdown = controller.markdown,
              carets.ordered.allSatisfy({ $0.isEmpty && markdown.isEmptyItem(at: $0.head) }) else { return false }
        let indent = controller.indent
        let change = carets.replacing { markdown.nesting(at: $0.head, deeper: deeper, indent: indent) ?? TextEdit($0.range, "") }
        guard change != nil else { return deeper }
        make(change, .other("Typing"))
        return true
    }

    /// Where ⌥← and ⌥→ go from `offset`: NSTextView's own words.
    private func word(from offset: Int, forward: Bool) -> Int {
        guard let tlm = textView?.textLayoutManager, let location = tlm.location(tlm.documentRange.location, offsetBy: offset),
              let to = tlm.textSelectionNavigation.destinationSelection(
                for: NSTextSelection(location, affinity: .downstream), direction: forward ? .forward : .backward, destination: .word,
                extending: false, confined: false)?.textRanges.first?.location
        else { return offset }
        return tlm.offset(from: tlm.documentRange.location, to: to)
    }

    /// Typed text, at every caret. `replacing`: what an input method or the
    /// accent menu (a key held down) says it goes in place of, around the
    /// first caret. False when there is only that one.
    func insert(_ text: String, replacing: NSRange) -> Bool {
        guard !applying, several != nil else { return false }
        if composing {
            // What was being composed goes, and the text comes everywhere.
            clearComposition()
        } else if replacing.location != NSNotFound, let carets = several, let length = document?.text.length {
            let main = carets.main
            let before = main.range.lowerBound - replacing.location, after = NSMaxRange(replacing) - main.range.upperBound
            make(carets.replacing(with: [text]) {
                let lower = min(max(0, $0.range.lowerBound - before), length)
                return lower..<max(lower, min($0.range.upperBound + after, length))
            }, .other("Typing"))
            return true
        }
        guard let carets = several else { return false }
        if text.isEmpty, carets.carets.allSatisfy(\.isEmpty) { return true }
        make(carets.replacing(with: [text]), .typing)
        return true
    }

    // MARK: Input methods

    /// An input method (or a dead key) is about to show what it composes,
    /// at the first caret: `show` does. The others follow the text, and get
    /// what comes of it (`insert`).
    func compose(_ show: () -> Void) -> Bool {
        guard !applying, let carets = several else { return false }
        if !composing {
            // It goes in place of the selections, all of them.
            if carets.carets.contains(where: { !$0.isEmpty }) { make(carets.replacing(with: [""]), .other("Typing")) }
            composing = several != nil
        }
        // (What is being composed is nothing to undo.)
        quietly(show)
        composing = composing && textView?.hasMarkedText() == true
        update()
        return true
    }

    /// The input method keeps what it shows: it is typed text then.
    func keepComposition() -> Bool {
        guard composing, !applying, let textView else { return false }
        let marked = textView.markedRange()
        let text = marked.location == NSNotFound ? "" : (textView.string as NSString).substring(with: marked)
        return insert(text, replacing: NSRange(location: NSNotFound, length: 0))
    }

    private func endComposition() {
        guard composing else { return }
        textView?.inputContext?.discardMarkedText()
        _ = keepComposition()
        composing = false
    }

    private func clearComposition() {
        quietly { textView?.clearMarkedText() }
        composing = false
    }

    /// Changes to the text that undo is not to know about.
    private func quietly(_ change: () -> Void) {
        let undo = textView?.undoManager
        applying = true
        undo?.disableUndoRegistration()
        change()
        undo?.enableUndoRegistration()
        applying = false
    }

    // MARK: Edits and undo

    private enum Kind: Equatable {
        case typing, deleting, other(String)

        var name: String {
            switch self {
            case .typing, .deleting: "Typing"
            case .other(let name): name
            }
        }
    }

    /// One undo (or redo): the edits that make it, the carets they leave
    /// and those there are now. Kept by the undo manager, and added to
    /// while the person types on.
    private final class Step {
        var edits: TextEdits
        let back: MultiCaret
        var now: MultiCaret
        let kind: Kind

        init(edits: TextEdits, back: MultiCaret, now: MultiCaret, kind: Kind) {
            self.edits = edits
            self.back = back
            self.now = now
            self.kind = kind
        }
    }

    /// Makes a change at every caret, as one step of undo: typing goes on
    /// with the step before it, as NSTextView's does.
    @discardableResult
    private func make(_ change: MultiCaret.Change?, _ kind: Kind) -> Bool {
        guard let change, let carets = several, let textView, let text = document?.text else { return false }
        let undo = change.edits.inverse(in: text)
        // (Saved since, or a recovery copy written: only a step of its own
        // tells the document that there is more to keep.)
        if let run, run.kind == kind, let document = controller?.document, document.isDocumentEdited, document.hasUnautosavedChanges,
           run.edits.absorb(change.edits, in: text) {
            guard apply(change.edits, leaving: change.carets) else { self.run = nil; return false }
            run.now = change.carets
            return true
        }
        run = nil
        guard apply(change.edits, leaving: change.carets) else { return false }
        let step = Step(edits: undo, back: carets, now: change.carets, kind: kind)
        register(step, with: textView)
        if kind == .typing || kind == .deleting { run = step }
        return true
    }

    private func register(_ step: Step, with textView: KiriTextView) {
        guard let manager = textView.undoManager else { return }
        manager.registerUndo(withTarget: textView) { textView in textView.carets.undo(step) }
        manager.setActionName(step.kind.name)
    }

    /// Takes a step back (and leaves the one that makes it again to redo).
    private func undo(_ step: Step) {
        run = nil
        guard let textView, let text = document?.text else { return }
        register(Step(edits: step.edits.inverse(in: text), back: step.now, now: step.back, kind: step.kind), with: textView)
        _ = apply(step.edits, leaving: step.back)
    }

    /// Makes `edits` in the text and leaves `carets`. The undo is the
    /// caller's: NSTextView's own would leave its one selection.
    private func apply(_ edits: TextEdits, leaving carets: MultiCaret) -> Bool {
        guard let textView, let storage = textView.textStorage, let lines = controller?.currentLineIndex,
              let attributes = controller?.textAttributes else { return false }
        var done = false
        quietly {
            // NSTextView's own typing ends here.
            textView.breakUndoCoalescing()
            guard textView.shouldChangeText(inRanges: edits.edits.map { NSValue(range: NSRange($0.range)) },
                                            replacementStrings: edits.edits.map(\.text)) else { return }
            // Lines one under the other are one edit to those who follow the
            // text (highlighting, git blame, the line index); carets apart
            // are one each, so the lines between them count as untouched.
            let together = zip(edits.edits, edits.edits.dropFirst()).allSatisfy {
                lines.line(at: $1.range.lowerBound) - lines.line(at: $0.range.upperBound) <= 1
            }
            if together { storage.beginEditing() }
            for edit in edits.edits.reversed() {
                storage.replaceCharacters(in: NSRange(edit.range), with: NSAttributedString(string: edit.text, attributes: attributes))
            }
            if together { storage.endEditing() }
            textView.didChangeText()
            textView.breakUndoCoalescing()
            done = true
        }
        if done {
            if carets.carets.count > 1 { isOn = true }
            take(carets)
        }
        return done
    }

    /// The text changed (`EditorController`'s text storage delegate). What
    /// wasn't done here the carets follow.
    func textEdited(old: Range<Int>, newLength: Int) {
        guard !applying || composing else { return }
        run = nil
        guard several != nil else { return }
        several?.textEdited(old: old, newLength: newLength)
        if !applying { DispatchQueue.main.async { [weak self] in self?.changed() } }
    }

    /// The selection is set by something else: only the first caret is left,
    /// unless it is where that caret went with the text (`textEdited`).
    func selectionSetOutside(_ ranges: [NSValue]) {
        guard !applying, let several, ranges != [NSValue(range: NSRange(several.main.range))] else { return }
        collapse()
    }

    func breakRun() { if !applying { run = nil } }

    // MARK: Copy, paste and the menus' edits

    var hasSelection: Bool { several?.carets.contains { !$0.isEmpty } ?? false }

    func copy() -> Bool {
        guard let carets = several, let text = document?.text else { return false }
        guard let selected = carets.selectedText(in: text) else { return true }
        board.clearContents()
        board.setString(selected, forType: .string)
        return true
    }

    func cut() -> Bool {
        guard copy() else { return false }
        if let carets = several, hasSelection { make(carets.replacing(with: [""]), .other("Cut")) }
        return true
    }

    func paste() -> Bool {
        guard let carets = several, let text = board.string(forType: .string) else { return false }
        let texts = MultiCaret.spread(text, over: carets.carets.count)
        let markdown = hasSelection ? controller?.markdown : nil
        make(carets.replacing(range: \.range) { range, n in
            let text = texts.count == 1 ? texts[0] : texts[n]
            return markdown?.link(range, to: text) ?? text
        }, .other("Paste"))
        return true
    }

    /// Edit ▸ Delete: the selections.
    func deleteSelections() -> Bool {
        guard let carets = several else { return false }
        make(carets.replacing(with: [""]), .other("Delete"))
        return true
    }

    /// Edit ▸ Transformations: every caret's selection, or the word it is in.
    func transform(_ change: (String) -> String) -> Bool {
        guard let textView, let carets = several, let text = document?.text else { return false }
        func range(_ caret: MultiCaret.Caret) -> Range<Int> {
            guard caret.isEmpty else { return caret.range }
            let word = textView.selectionRange(forProposedRange: NSRange(caret.range), granularity: .selectByWord)
            return word.location..<NSMaxRange(word)
        }
        make(carets.replacing(selecting: true, range: range) { range, _ in change(text.substring(with: NSRange(range))) },
             .other("Change Case"))
        return true
    }

    /// Format ▸ Shift Right and Left, and Toggle Comment.
    func shiftLines(right: Bool, indent: IndentStyle) -> Bool {
        guard let carets = several, let document else { return false }
        make(carets.shifting(right: right, indent: indent, in: document), .other(right ? "Shift Right" : "Shift Left"))
        return true
    }

    func toggleComment(_ syntax: CommentSyntax) -> Bool {
        guard let carets = several, let document else { return false }
        make(carets.togglingComment(syntax, in: document), .other("Toggle Comment"))
        return true
    }

    /// Format ▸ Bold and Italic.
    func toggleEmphasis(_ emphasis: MarkdownEditing.Emphasis, in markdown: MarkdownEditing, _ name: String) -> Bool {
        guard let carets = several else { return false }
        make(carets.emphasizing(emphasis, in: markdown), .other(name))
        return true
    }

    // MARK: Showing them

    /// `carets` are the carets now: the first is the text view's selection.
    private func take(_ carets: MultiCaret, revealing: Bool = true) {
        guard let textView else { return }
        several = carets.carets.count > 1 ? carets : nil
        if several == nil { isOn = deliberate }
        let was = applying
        applying = true
        textView.setSelectedRange(NSRange(carets.main.range))
        applying = was
        // The newest is where the person is looking.
        if revealing { textView.scrollRangeToVisible(NSRange(location: carets.newest.head, length: 0)) }
        changed()
    }

    private func changed() {
        guard let model = controller?.model, let lines = controller?.currentLineIndex else { return }
        let caretLines = several?.caretLines(lines) ?? []
        controller?.gutter?.caretLines = caretLines
        let count = isOn ? max(1, caretLines.count) : nil
        if model.multiLineCount != count {
            let was = model.multiLineCount
            model.multiLineCount = count
            announce(count.map { StatusText.spokenMultiLine(lines: $0) } ?? "One caret", turned: (was == nil) != (count == nil))
        }
        // Once the text is laid out as it is now.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // (What is in the viewport is known once it is laid out.)
            if self.several != nil { self.textView?.textLayoutManager?.textViewportLayoutController.layoutViewport() }
            self.update(animated: true)
        }
    }

    /// VoiceOver doesn't see the other carets: it is told how many lines
    /// they are on.
    private func announce(_ text: String, turned: Bool) {
        guard let textView, textView.window?.firstResponder === textView else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: (turned ? NSAccessibilityPriorityLevel.high : .medium).rawValue])
    }

    /// Draws the others where they are now (after the layout, the viewport,
    /// the focus or the animation setting changed).
    func update(animated: Bool = false) {
        guard let textView else { return }
        if layers == nil {
            guard several != nil else { return }
            layers = CaretLayers(textView: textView)
        }
        layers?.update(several, animated: animated)
        if several == nil, layers?.isEmpty == true { layers = nil }
    }

    func updateColors() { layers?.updateColors() }

    #if DEBUG || KIRI_SELFTEST
    /// What is drawn of the other carets, for the self-test.
    var shown: (carets: [NSRect], lines: Int, selections: Int) {
        (layers?.caretFrames ?? [], layers?.lineCount ?? 0, layers?.selectionCount ?? 0)
    }
    #endif
}
