import AppKit
import KiriKit
import KiriSyntax

/// Edit ▸ Expand Selection and Shrink Selection: the word, the sentence or
/// the expression, and each larger part up to all of the text, and back.
///
/// Each press finds the parts around the selection again, from the parse
/// that the colors come from (`SyntaxSnapshot.steps`) and from the text
/// (`SelectionSteps`), and selects the smallest that is larger. Only the way
/// back is kept.
final class EditorSelection {
    /// How long a press waits for the parse of an edit just made (seconds).
    /// After that it goes by the text alone.
    static let parseWait = 0.2

    private weak var controller: EditorController?
    private var history = SelectionHistory()
    /// This changes the selection, and nobody else.
    private var isSelecting = false
    /// Counts the edits.
    private var version = 0

    /// Presses that wait for a parse, and the text and selection they were for.
    private struct Waiting {
        let id: Int
        let version: Int
        let selection: NSRange
        var presses = 1
    }
    private var waiting: Waiting?
    private var lastID = 0

    init(controller: EditorController) {
        self.controller = controller
    }

    func expand() {
        guard let controller, controller.canSelectBySteps, let textView = controller.textView else { return }
        guard let syntax = controller.syntax, syntax.isParsing else { return step() }
        let selection = textView.selectedRange()
        if let waiting, waiting.version == version, waiting.selection == selection {
            self.waiting?.presses += 1
            return
        }
        lastID += 1
        let id = lastID
        waiting = Waiting(id: id, version: version, selection: selection)
        // The first of the two goes on.
        syntax.whenParsed { [weak self] in self?.goOn(id) }
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.parseWait) { [weak self] in
            MainActor.assumeIsolated { self?.goOn(id) }
        }
    }

    func shrink() {
        waiting = nil
        guard let controller, controller.canSelectBySteps, let textView = controller.textView,
              let before = history.shrunk(from: Self.range(textView.selectedRange())) else { return }
        select(before, in: textView)
    }

    /// The text changed: the steps were of the text before.
    func textEdited() {
        version += 1
        history.clear()
    }

    /// Any other change of the selection ends the steps.
    func selectionChanged() {
        guard !isSelecting, !history.isEmpty, let textView = controller?.textView,
              !history.holds(Self.range(textView.selectedRange())) else { return }
        history.clear()
    }

    // MARK: A step

    private func goOn(_ id: Int) {
        guard let waiting, waiting.id == id else { return }
        self.waiting = nil
        // (A result for a text or a selection of before is dropped.)
        guard waiting.version == version, let controller, controller.canSelectBySteps,
              controller.textView?.selectedRange() == waiting.selection else { return }
        for _ in 0..<waiting.presses { step() }
    }

    private func step() {
        guard let controller, let textView = controller.textView, let storage = textView.textStorage,
              controller.currentLineIndex.length == storage.length else { return }
        let selection = Self.range(textView.selectedRange())
        let parts = parts(around: selection, in: storage.string as NSString, textView: textView, controller: controller)
        guard let next = SelectionSteps.next(after: selection, in: parts) else { return }
        select(next, in: textView)
        // (What is selected now, should something have changed it.)
        history.expanded(from: selection, to: Self.range(textView.selectedRange()))
    }

    /// The view stays where it is: the start or the end of a large part is
    /// not what the person looks at.
    private func select(_ range: Range<Int>, in textView: KiriTextView) {
        isSelecting = true
        textView.setSelectedRange(NSRange(range))
        isSelecting = false
    }

    /// What the selection can become, in no order.
    private func parts(around selection: Range<Int>, in text: NSString, textView: KiriTextView,
                       controller: EditorController) -> [Range<Int>] {
        let lines = controller.currentLineIndex
        let isProse = [Language.plainText.id, Language.markdown.id].contains(controller.model.language.id)
        let snapshot = controller.syntax?.currentSnapshot
        let steps = snapshot?.steps(around: selection) ?? []
        /// The comment, the string or the text of Markdown the selection is in.
        let words = steps.first { $0.kind == .prose || $0.kind == .string }

        var parts: [Range<Int>?] = steps.map(\.range)
        parts.append(0..<text.length)
        parts.append(isProse || words != nil ? word(around: selection, in: text, textView: textView)
                         : SelectionSteps.identifier(around: selection, in: text))
        /// Where to look for the sentence.
        var bounds: Range<Int>?
        if let words, words.kind == .prose {
            bounds = isProse ? words.range : SelectionSteps.commentText(words.range, in: text, keeping: selection)
        }
        if snapshot == nil {
            // (A log can have no empty line near.)
            let paragraph = isProse ? SelectionSteps.paragraph(around: selection, in: text, lines: lines) : nil
            let part = paragraph ?? SelectionSteps.lines(around: selection, in: text, lines: lines)
            parts.append(part)
            if isProse { bounds = part }
        }
        if let bounds { parts.append(SelectionSteps.sentence(around: selection, in: text, within: bounds)) }
        return parts.compactMap(\.self)
    }

    /// The word of the language ("don't", a word of Japanese) that touches
    /// the selection: what a double-click selects.
    private func word(around selection: Range<Int>, in text: NSString, textView: KiriTextView) -> Range<Int>? {
        for offset in [selection.lowerBound, selection.lowerBound - 1] where offset >= 0 && SelectionSteps.isWord(at: offset, in: text) {
            let word = textView.selectionRange(forProposedRange: NSRange(location: offset, length: 0), granularity: .selectByWord)
            if word.location <= selection.lowerBound, NSMaxRange(word) >= selection.upperBound { return Self.range(word) }
        }
        return nil
    }

    private static func range(_ range: NSRange) -> Range<Int> { range.location..<NSMaxRange(range) }
}
