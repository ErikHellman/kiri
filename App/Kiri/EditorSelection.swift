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
        let (parts, word) = parts(around: selection, in: storage.string as NSString, textView: textView, controller: controller)
        guard let next = SelectionSteps.next(after: selection, in: parts, word: word) else { return }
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

    /// What the selection can become, in no order, and the word.
    private func parts(around selection: Range<Int>, in text: NSString, textView: KiriTextView,
                       controller: EditorController) -> (parts: [Range<Int>], word: Range<Int>?) {
        let lines = controller.currentLineIndex
        let language = controller.model.language
        let isMarkdown = language.id == Language.markdown.id
        let isProse = isMarkdown || language.id == Language.plainText.id
        let snapshot = controller.syntax?.currentSnapshot
        let steps = snapshot?.steps(around: selection) ?? []
        /// The comment, the string or the text of Markdown the selection is in.
        var words = steps.first { $0.kind == .prose || $0.kind == .string }
        // (Line comments one below the other are one comment, but the tree has
        // no node for all of them.)
        if words == nil, !selection.isEmpty, SelectionSteps.isLineComment(at: selection.lowerBound, in: text, lines: lines) {
            words = snapshot?.steps(around: selection.lowerBound..<selection.lowerBound).first { $0.kind == .prose }
        }

        var parts = steps.map(\.range) + [0..<text.length]
        if let words, words.kind == .prose {
            if isProse {
                parts += [SelectionSteps.sentence(around: selection, in: text, within: words.range, marks: .quote)].compactMap(\.self)
                // (`[text]`, `(url)` and inline code are no nodes in this tree.)
                parts += SelectionSteps.pairs(around: selection, in: text, within: words.range)
            } else {
                let comment = SelectionSteps.comment(words.range, in: text, lines: lines)
                if comment.range != words.range { parts.removeAll { $0 == words.range } }
                parts.append(comment.range)
                parts += [SelectionSteps.sentence(around: selection, in: text, within: comment.text, marks: comment.marks)].compactMap(\.self)
            }
        }
        if snapshot == nil {
            // (A log can have no empty line near.)
            let paragraph = isProse ? SelectionSteps.paragraph(around: selection, in: text, lines: lines) : nil
            let line = SelectionSteps.lines(around: selection, in: text, lines: lines)
            let part = paragraph ?? (isProse ? line : SelectionSteps.trimmed(line, in: text, keeping: selection))
            parts.append(part)
            if isProse { parts += [SelectionSteps.sentence(around: selection, in: text, within: part)].compactMap(\.self) }
            if isMarkdown { parts += SelectionSteps.pairs(around: selection, in: text, within: part) }
            if !isProse { parts += SelectionSteps.structure(around: selection, in: text, lines: lines, language: language) }
        } else {
            let line = SelectionSteps.trimmed(SelectionSteps.lines(around: selection, in: text, lines: lines), in: text, keeping: selection)
            if SyntaxStep.needsLine(line, in: steps) { parts.append(line) }
        }
        let word = isProse || words != nil ? word(around: selection, in: text, textView: textView)
            : SelectionSteps.identifier(around: selection, in: text)
        return (parts, word)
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
