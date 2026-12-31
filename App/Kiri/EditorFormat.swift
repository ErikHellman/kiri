import AppKit
import KiriKit

/// Format ▸ Format Document (⌥⌘J): the selection, or without one the whole
/// text, laid out again by the formatter of its language
/// (`TextFormatters`), with the rules of its folder (`FormatRules`).
///
/// The work is off the main thread. An edit while it runs ends it: what it
/// worked on is gone.
extension EditorController {
    static let formatTitle = "Format Document"

    func formatText() {
        guard let document, document.holdsText, let textView, textView.isEditable, !textView.hasMarkedText(),
              tab?.showsTextPreview != true else { NSSound.beep(); return }
        endFormatting()
        let text = document.text
        // JSON pasted into a new document is plain text until now.
        let isUnknown = model.language == .plainText
        guard let language = isUnknown ? TextFormatters.language(of: text) : model.language else {
            show(FormatProblem(FormatError("Kiri formats JSON, YAML, TOML, XML and Markdown, and this is Plain Text. Choose its language first"), in: text))
            return
        }
        // (The formats have their id as an extension. The first of the set is
        // another one in each launch, such as "jsonl", which has other rules.)
        let name = document.fileURL?.lastPathComponent ?? document.place?.lastPathComponent ?? "untitled." + language.id
        // (A file on a host: Kiri doesn't look for rules there.)
        let folder = tab?.window?.tabs.folder
        let place = document.remote != nil ? nil
            : document.fileURL ?? (folder?.remote == nil ? folder?.root.url.appendingPathComponent(name) : nil)
        // As it is now, not as it was a moment ago.
        _ = indent
        var indentation = model.indentation
        if isUnknown { indentation.language = language.indent }
        let selection = Range(textView.selectedRange()) ?? 0..<0
        let lineEnding = document.lineEnding

        formatting = Task { [weak self] in
            let result = await Self.format(text, in: language, name: name, at: place, selection: selection, indentation: indentation, lineEnding: lineEnding)
            guard let self, !Task.isCancelled, self.document === document else { return }
            formatting = nil
            switch result {
            case .success(let (edit, lineEnding)):
                if isUnknown { model.language = language }
                apply(edit, lineEnding: lineEnding, to: document)
            case .failure(let error): show(FormatProblem(error, in: text))
            }
        }
    }

    /// Ends a run that still works, and takes the last one's notice away.
    func endFormatting() {
        formatting?.cancel()
        formatting = nil
        if model.formatProblem != nil { model.formatProblem = nil }
    }

    @concurrent private nonisolated static func format(
        _ text: String, in language: Language, name: String, at place: URL?, selection: Range<Int>, indentation: Indentation,
        lineEnding: LineEnding
    ) async -> Result<(TextEdit?, LineEnding?), FormatError> {
        let rules = place.map { FormatRules(for: $0) } ?? FormatRules()
        var options = rules.options(for: language, indentation: indentation)
        // Only what is to change: with nothing to do, a formatter can say why.
        if options.lineEnding == lineEnding { options.lineEnding = nil }
        let request = FormatRequest(text: text, language: language, fileName: name, selection: selection, options: options)
        do {
            return .success((try await request.run(), request.isWhole ? options.lineEnding : nil))
        } catch {
            return .failure(error as? FormatError ?? FormatError(error.localizedDescription))
        }
    }

    /// One step of undo: the edit and the line endings are made in one turn
    /// of the run loop, which the undo manager keeps together.
    private func apply(_ edit: TextEdit?, lineEnding: LineEnding?, to document: KiriDocument) {
        defer { endUndoStep() }
        if let lineEnding { document.setLineEnding(lineEnding) }
        guard let edit, let textView, textView.isEditable else { return }
        // Carets are of the text that goes.
        textView.carets.leave()
        let old = textView.string as NSString
        let selection = textView.selectedRange()
        let hasQuotes = model.language == .markdown
        let start = edit.caret(from: selection.location, in: old, hasQuotes: hasQuotes)
        let end = selection.length == 0 ? start : max(start, edit.caret(from: NSMaxRange(selection), in: old, hasQuotes: hasQuotes))
        guard replaceText(in: NSRange(edit.range), with: edit.text, actionName: Self.formatTitle) else { return }
        textView.setSelectedRange(NSRange(location: start, length: end - start))
        textView.scrollRangeToVisible(NSRange(location: start, length: 0))
        // What it is indented with now is what the text shows.
        readIndentAfresh()
    }

    /// AppKit closes the undo group after an event, and only then does the
    /// document know that it is edited (the tab's dot, the Save button).
    /// No event comes with the end of a task, so this sends one.
    func endUndoStep() {
        guard let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                             windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) else { return }
        NSApp.postEvent(event, atStart: false)
    }

    private func show(_ problem: FormatProblem) {
        model.formatProblem = problem
        guard let textView else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: problem.text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
