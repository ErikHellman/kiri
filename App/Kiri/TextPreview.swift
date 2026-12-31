import AppKit
import KiriKit
import KiriMarkdown

/// What the switch in the top bar (View ▸ Markdown Preview or Table Preview,
/// ⌃⌘P) shows in the place of a tab's text, or beside it: the text in
/// another form, for reading: `MarkdownPreview` (a page), `HTMLPreview`,
/// `TablePreview` and `RichTextPreview`.
///
/// Made the first time a tab shows it, never at launch, and kept with the
/// tab. Switching keeps the place, as a line of the text.
protocol TextPreview: AnyObject {
    /// What goes in the tab's slot (`TabEditorSlot`).
    var view: NSView { get }
    /// The view in it that takes the keyboard.
    var keyView: NSView { get }
    /// It shows the text: the slot can put it in the editor's place.
    var isReady: Bool { get }
    /// The line of the text at the top of the preview (1-based).
    var topLine: Int { get }
    /// `topLine` when the preview was last switched to: if it is still
    /// that, the text stays where it was.
    var enteredLine: Int { get }
    /// Shows `text` (of `file`), with `line` at the top if given, and calls
    /// `ready` once it does. A later call takes the place of an earlier one.
    func show(text: String, file: URL?, line: Int?, ready: (() -> Void)?)
    /// The editor's text size or font may have changed.
    func restyle()
}

extension TextPreview {
    var keyView: NSView { view }
}

/// The kinds of preview a tab can have, by its language.
enum TextPreviewKind: CaseIterable {
    case markdown, html, svg, table, calendar, mail, richText

    /// What shows it: a kind of the same can take its place.
    enum Form { case page, html, table, richText }

    var form: Form {
        switch self {
        case .markdown, .svg, .calendar, .mail: .page
        case .html: .html
        case .table: .table
        case .richText: .richText
        }
    }

    /// In the View menu.
    var title: String {
        switch self {
        case .markdown: "Markdown Preview"
        case .html: "HTML Preview"
        case .svg: "SVG Preview"
        case .table: "Table Preview"
        case .calendar: "Calendar Preview"
        case .mail: "Mail Preview"
        case .richText: "RTF Preview"
        }
    }

    /// What the switch in the top bar is for (accessibility), and its help.
    var switchLabel: String {
        switch self {
        case .markdown: "Show Markdown as"
        case .html: "Show HTML as"
        case .svg: "Show SVG as"
        case .table: "Show CSV as"
        case .calendar: "Show calendar as"
        case .mail: "Show mail as"
        case .richText: "Show RTF as"
        }
    }

    var switchHelp: String {
        switch self {
        case .markdown: "Show the text or the rendered Markdown"
        case .html: "Show the text or the page"
        case .svg: "Show the text or the picture"
        case .table: "Show the text or the table"
        case .calendar: "Show the text or the events"
        case .mail: "Show the text or the mail as it reads"
        case .richText: "Show the text of the file or how it reads"
        }
    }

    /// The side of the window that has it (accessibility).
    var besideLabel: String {
        switch self {
        case .table: "Table beside the text"
        case .svg: "Picture beside the text"
        case .markdown, .html, .calendar, .mail, .richText: "Preview beside the text"
        }
    }

    /// The top bar's button that shows both, and its help.
    var showBesideLabel: String {
        switch self {
        case .table: "Show Text and Table Side by Side"
        case .svg: "Show Text and Picture Side by Side"
        case .markdown, .html, .calendar, .mail, .richText: "Show Text and Preview Side by Side"
        }
    }

    var showBesideHelp: String {
        switch self {
        case .table: "Show the text and the table side by side"
        case .svg: "Show the text and the picture side by side"
        case .markdown, .html, .calendar, .mail, .richText: "Show the text and the preview side by side"
        }
    }

    fileprivate var event: String {
        switch self {
        case .markdown: "markdown_preview"
        case .html: "html_preview"
        case .svg: "svg_preview"
        case .table: "table_preview"
        case .calendar: "calendar_preview"
        case .mail: "mail_preview"
        case .richText: "rtf_preview"
        }
    }
}

extension DocumentTab {
    /// What the tab's text can show as: its language is Markdown (from the
    /// file's name or picked), HTML or CSV, or it is an SVG file (shown as
    /// XML), and it isn't as long as a large file.
    var previewKind: TextPreviewKind? { Self.previewKind(of: document, language: model.language) }

    private static func previewKind(of document: KiriDocument, language: Language) -> TextPreviewKind? {
        guard document.holdsText, !document.holdsLongText else { return nil }
        if language == .markdown { return .markdown }
        if language == .html { return .html }
        if language == .csv { return .table }
        if language == .calendar { return .calendar }
        if language == .email { return .mail }
        switch document.place?.pathExtension.lowercased() {
        case "svg": return language == .xml ? .svg : nil
        case "rtf": return language == .plainText ? .richText : nil
        default: return nil
        }
    }

    /// The tab's text can still show as what `textPreview` shows.
    var previewStillFits: Bool {
        let form: TextPreviewKind.Form? = switch textPreview {
        case nil: nil
        case is TablePreview: .table
        case is RichTextPreview: .richText
        case is HTMLPreview: .html
        default: .page
        }
        return previewKind != nil && previewKind?.form == form
    }

    /// The preview that shows can show `new` too, which is about to take
    /// this tab (`replaceDocument`). An SVG or RTF file opens on its
    /// preview anew.
    func previewFits(_ new: KiriDocument) -> Bool {
        !opensOnPreview && previewKind?.form == Self.previewKind(of: new, language: new.detectedLanguage)?.form
    }

    var canPreviewText: Bool { previewKind != nil }

    /// The file is an SVG: its preview is its picture.
    var isSVG: Bool { document.place?.pathExtension.lowercased() == "svg" }

    /// The file that View ▸ Open in Browser opens: an HTML file on this Mac.
    var browserFile: URL? { model.language == .html ? document.location : nil }

    /// Few read the text of an SVG or RTF file: it opens on its preview.
    private var opensOnPreview: Bool { previewKind == .svg || previewKind == .richText }

    /// An SVG file opens on its picture, and an RTF file as it reads (the
    /// Text / Preview switch, as for Markdown, goes to its text).
    func openOnPreview() {
        guard document.remote?.isReady != false, opensOnPreview, !showsTextPreview else { return }
        opensInPreview = true
        setTextPreview(true)
    }

    /// Accept or Deny on the notice of what the preview holds back.
    func answerPreviewNotice(accept: Bool) {
        if let page = textPreview as? HTMLPreview {
            page.answerNotice(accept: accept)
        } else {
            markdownPreview?.answerExternal(accept: accept)
        }
    }

    /// The preview for what the tab's text is now, made if need be.
    private func makePreview() -> (any TextPreview)? {
        switch previewKind {
        case nil: return nil
        case .markdown, .svg, .calendar, .mail:
            let preview = markdownPreview ?? MarkdownPreview(tab: self)
            markdownPreview = preview
            textPreview = preview
        case .html:
            textPreview = textPreview as? HTMLPreview ?? HTMLPreview(tab: self)
        case .table:
            let preview = tablePreview ?? TablePreview(tab: self)
            tablePreview = preview
            textPreview = preview
        case .richText:
            let preview = textPreview as? RichTextPreview ?? RichTextPreview(tab: self)
            textPreview = preview
        }
        return textPreview
    }

    private func trackPreview(beside: Bool) {
        guard let kind = previewKind else { return }
        if kind == .table { return Telemetry.track(kind.event, ["beside": beside]) }
        let event = kind.event
        if beside { Telemetry.track(event, ["beside": true]) } else { Telemetry.track(event) }
    }

    /// Switches between the text and the preview, which opens at `line`
    /// (1-based), or at the part of the file at the top of the text.
    func setTextPreview(_ on: Bool, line: Int? = nil) {
        if on {
            guard canPreviewText, !showsTextPreview else { return }
            // In the editor's place, not beside it as well: one view.
            if previewsBeside { window?.tabs.endSplit() }
            showsTextPreview = true
            container.textView.carets.leave()
            trackPreview(beside: false)
            guard let preview = makePreview() else { return }
            // The preview is laid out and scrolled at the size it will show
            // at: at another width the same scroll offset is another part
            // of a page.
            if preview.view.superview == nil, container.bounds.width > 0 { preview.view.frame = container.frame }
            if let line { controller.scroll(toTopLine: line - 1) }
            preview.show(text: previewText, file: document.location, line: line ?? lineForPreview) { [weak self] in
                guard let self, self.showsTextPreview else { return }
                self.opensInPreview = false
                self.showInSlot(focus: true)
            }
        } else {
            guard showsTextPreview else { return }
            showsTextPreview = false
            opensInPreview = false
            let preview = textPreview
            let hadKeyboard = preview.map { ($0.view.window?.firstResponder as? NSView)?.isDescendant(of: $0.view) == true } ?? false
            showInSlot(focus: false)
            previewLeftAt = preview?.topLine
            // Back at the line the preview was scrolled to, if it was.
            if let preview, preview.topLine != preview.enteredLine { controller.scroll(toTopLine: preview.topLine - 1) }
            if hadKeyboard { controller.focus() }
        }
    }

    /// A link to a note led to this tab (`NoteLink`): it goes to `heading`,
    /// if the text has that. A tab made for the link (`isNew`) opens on the
    /// preview, where the reader was; one that was open stays as it is.
    func showNote(at heading: String?, isNew: Bool) async {
        var line: Int?
        if let heading {
            let text = previewText
            line = await Task.detached(priority: .userInitiated) { MarkdownHTML.line(ofHeading: heading, in: text) }.value
        }
        if showsTextPreview || previewsBeside {
            guard let line else { return }
            controller.scroll(toTopLine: line - 1)
            textPreview?.show(text: previewText, file: document.location, line: line, ready: nil)
        } else if isNew, previewKind == .markdown {
            setTextPreview(true, line: line)
        } else if let line {
            controller.goTo(line: line)
        }
    }

    /// The text changed under the preview (File ▸ Revert, the file changed
    /// on disk, the preview tab took another file): it shows the new one, or
    /// goes if the tab can't show one any more.
    func previewTextChanged() {
        if previewsBeside { return textChangedBesidePreview() }
        guard showsTextPreview else { return }
        // (After the language has followed the new file.)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.showsTextPreview else { return }
            guard self.previewStillFits else { return self.setTextPreview(false) }
            self.textPreview?.show(text: self.previewText, file: self.document.location, line: nil, ready: nil)
        }
    }

    /// Another language was picked, or the file got another name: the
    /// preview of the one before goes.
    func previewLanguageChanged() {
        guard !previewStillFits else { return }
        setTextPreview(false)
        if previewsBeside { window?.tabs.endSplit() }
    }

    /// A double-click on a word of the preview: the caret goes there in the
    /// text, and the keyboard with it. Beside the preview the text scrolls
    /// only if the word isn't in sight; in its place, the text shows first.
    func showText(at place: MarkdownPlace) {
        guard showsTextPreview || previewsBeside else { return }
        setTextPreview(false)
        controller.goToWord(line: place.line, column: place.column)
    }

    var previewText: String { controller.textView?.string ?? document.text }

    /// The line at the top of the text (1-based).
    private var topTextLine: Int { (controller.currentPosition()?.topLine ?? 0) + 1 }

    /// The line that the preview opens at: the one at the top of the text.
    /// The text can come to rest a line off the one it was scrolled to, and
    /// in a sorted table the next line of the file is another place: if the
    /// text is still where the preview left it, the preview goes back to
    /// where it was.
    private var lineForPreview: Int {
        let line = topTextLine
        guard let left = previewLeftAt, abs(left - line) <= 1 else { return line }
        return left
    }

    /// Puts the editor or the preview in the window, if this tab shows.
    /// (The keyboard goes to the preview only on the keyboard's side.)
    private func showInSlot(focus: Bool) {
        guard let window, let slot = window.slot(for: self) else { return }
        slot.show(self)
        if focus, window.tabs.selectedTab === self, let view = textPreview?.keyView, view.window != nil {
            view.window?.makeFirstResponder(view)
        }
    }

    // MARK: Beside the text

    /// The window shows this tab's preview beside its text (View ▸ Preview
    /// to the Side).
    var previewsBeside: Bool {
        guard let tabs = window?.tabs else { return false }
        return tabs.beside == .preview && tabs.selectedTab === self
    }

    /// The preview beside the text: made now, at the part of the file at
    /// the top of the text, and shown on its side once it is ready.
    func startPreviewBeside() {
        guard let preview = makePreview() else { return }
        scrollSync.pageStarts()
        if preview.view.superview == nil, container.bounds.width > 0 {
            var frame = container.frame
            frame.size.width = max(frame.width / 2, 200)
            preview.view.frame = frame
        }
        preview.show(text: previewText, file: document.location, line: lineForPreview) { [weak self] in
            guard let self, self.previewsBeside else { return }
            self.window?.previewSlot(for: self)?.showPreviewBeside(self)
        }
        trackPreview(beside: true)
    }

    /// The text changed while its preview shows beside it: the preview
    /// follows, a moment after the last key (each time it reads the whole
    /// file), keeping its place.
    func textChangedBesidePreview() {
        guard previewsBeside else { return }
        scrollSync.textEdited()
        besideRender?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.previewsBeside else { return }
            guard self.previewStillFits else { self.window?.tabs.endSplit(); return }
            self.textPreview?.show(text: self.previewText, file: self.document.location, line: nil, ready: nil)
        }
        besideRender = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

extension EditorController {
    /// Scrolls the text so `line` (0-based) is at the top, the selection
    /// as it is.
    func scroll(toTopLine line: Int) {
        guard let textView else { return }
        let selection = textView.selectedRange()
        pendingPosition = FilePosition(selection: selection.location..<NSMaxRange(selection), topLine: line,
                                       in: currentLineIndex)
        applyPendingPosition()
    }
}
