import AppKit
import KiriKit

/// What the switch in the top bar (View ▸ Markdown Preview, ⌃⌘P) shows in
/// the place of a tab's text, or beside it: the text in another form, for
/// reading. `MarkdownPreview` is one.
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
enum TextPreviewKind {
    case markdown, svg
}

extension DocumentTab {
    /// What the tab's text can show as: its language is Markdown (from the
    /// file's name or picked), or it is an SVG file (shown as XML), and it
    /// isn't a large file (read-only).
    var previewKind: TextPreviewKind? {
        guard document.holdsText else { return nil }
        if model.language == .markdown { return .markdown }
        return isSVG && model.language == .xml ? .svg : nil
    }

    var canPreviewText: Bool { previewKind != nil }

    /// The file is an SVG: its preview is its picture.
    var isSVG: Bool { document.place?.pathExtension.lowercased() == "svg" }

    /// The preview for what the tab's text is now, made if need be.
    private func makePreview() -> (any TextPreview)? {
        switch previewKind {
        case nil: return nil
        case .markdown, .svg:
            let preview = markdownPreview ?? MarkdownPreview(tab: self)
            markdownPreview = preview
            textPreview = preview
        }
        return textPreview
    }

    private func trackPreview(beside: Bool) {
        let event = isSVG ? "svg_preview" : "markdown_preview"
        if beside { Telemetry.track(event, ["beside": true]) } else { Telemetry.track(event) }
    }

    /// Switches between the text and the preview.
    func setTextPreview(_ on: Bool) {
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
            preview.show(text: previewText, file: document.location, line: topTextLine) { [weak self] in
                guard let self, self.showsTextPreview else { return }
                self.opensInPreview = false
                self.showInSlot(focus: true)
            }
        } else {
            guard showsTextPreview else { return }
            showsTextPreview = false
            opensInPreview = false
            let preview = textPreview
            let hadKeyboard = preview.map { $0.view.window?.firstResponder === $0.keyView } ?? false
            showInSlot(focus: false)
            // Back at the line the preview was scrolled to, if it was.
            if let preview, preview.topLine != preview.enteredLine { controller.scroll(toTopLine: preview.topLine - 1) }
            if hadKeyboard { controller.focus() }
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
            guard self.canPreviewText else { return self.setTextPreview(false) }
            self.textPreview?.show(text: self.previewText, file: self.document.location, line: nil, ready: nil)
        }
    }

    private var previewText: String { controller.textView?.string ?? document.text }

    /// The line at the top of the text (1-based).
    private var topTextLine: Int { (controller.currentPosition()?.topLine ?? 0) + 1 }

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
        if preview.view.superview == nil, container.bounds.width > 0 {
            var frame = container.frame
            frame.size.width = max(frame.width / 2, 200)
            preview.view.frame = frame
        }
        preview.show(text: previewText, file: document.location, line: topTextLine) { [weak self] in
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
        besideRender?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.previewsBeside else { return }
            guard self.canPreviewText else { self.window?.tabs.endSplit(); return }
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
