import AppKit
import KiriKit
import KiriSyntax
import SwiftUI

/// What the status bar shows and the menus act on, for one tab.
@Observable final class EditorModel {
    var line = 1
    var column = 1
    var selectedLength = 0
    var lineCount = 1
    /// How many lines have a caret while multi-line editing is on
    /// (`EditorCarets`), nil while it is off.
    var multiLineCount: Int?
    var language = Language.plainText
    /// The side that the lines start from, as chosen for this file (View ▸
    /// Text Direction). `EditorController.setDirection` changes it.
    var direction = TextDirection.automatic
    /// The room the status bar keeps for the position, so it doesn't change
    /// width as the caret moves.
    var positionReserve = StatusText.Reserve()
    /// What the file indents with, and why (`EditorController.indent`):
    /// what Tab, Shift Right and Shift Left use.
    var indentation = Indentation()
    /// Why Format Document left the text as it is, until the next edit
    /// (`EditorFormat.swift`).
    var formatProblem: FormatProblem?
    /// The first-run hint shows: the document is untitled, was empty when
    /// it opened and has had nothing put in it since.
    var showsStartHint = false
    /// The status bar fades while the person types or scrolls.
    let statusRest = StatusBarRest()
    /// The folder sidebar has the keyboard (⇧⌘E moves it there and back).
    var sidebarHasFocus = false
    /// The sidebar shows the keyboard's row: it has the keyboard, in the
    /// key window.
    var sidebarShowsKeyboard = false
    /// Bumped to ask the sidebar to take the keyboard.
    var sidebarFocusRequest = 0
    /// The file is in a git repository, and there is a git to ask: Git
    /// Blame can show (`EditorBlame`).
    var blameAvailable = false
    /// This tab shows the git blame column (View ▸ Git Blame).
    var showsBlame = false
    /// The text differs from its last commit: the gutter marks the lines
    /// (`EditorChanges`), and View ▸ Next Change and the rest are on.
    var hasGitChanges = false
    /// The text is of a format that folds (`EditorFolding`): View ▸ Fold and
    /// the rest are on.
    var canFold = false
    /// Set by the editor once it exists.
    @ObservationIgnored weak var controller: EditorController?
    /// The read-only viewer, when the tab shows a large file: find and Go
    /// to Line work on it instead of the editor.
    @ObservationIgnored weak var large: LargeFileViewer?
    /// What the status bar says of a large file, while the tab shows one.
    var largeStatus: LargeFileStatus?
    /// The viewer, when the tab shows a picture, a video, a PDF, a document or an archive.
    @ObservationIgnored weak var media: MediaViewer?
    /// What the status bar says of it: the tab shows no text, so it has
    /// no position, language or format either.
    var mediaStatus: MediaStatus?
    /// The view of the file's bytes, while the tab shows them: find and Go
    /// to Offset work on it.
    @ObservationIgnored weak var hex: HexViewer?
    /// What the status bar says of them.
    var hexStatus: HexStatus?
    /// What the status bar says of a CSV file while the tab shows it as a
    /// table (`TablePreview`).
    var tableStatus: TableStatus?
    /// Find and replace (⌘F) and the command palette (⌘K): the glass bars
    /// that float over the top of the editor, one at a time (opening one
    /// closes the other). Go to Line (⌘L) is the palette's `:` mode, and
    /// `goToLine` what that mode does to the editor.
    let find = FindController()
    let palette = PaletteController()
    let goToLine = GoToLineController()
    /// Marking a PDF's text, and its bar.
    let annotate = AnnotateController()
    /// Ask AI: its prompt and its review.
    let ai = AIAssistant()

    init() {
        find.model = self
        goToLine.model = self
        palette.model = self
        annotate.model = self
        ai.model = self
    }

    /// A bar opened, closed or changed height: the editor keeps what it
    /// scrolls to clear of it.
    func overlayChanged() {
        // (The palette covers some of the text while it lists files and
        // commands, and is gone again; while a line is typed, the line
        // shows below it.)
        let height = find.isOpen ? FindBar.obstruction(replace: find.showsReplace)
            : goToLine.isOpen ? CommandPalette.lineObstruction : annotate.isOpen ? annotate.obstruction
            : ai.showsCard && ai.anchor == nil ? AIPrompt.obstruction : 0
        controller?.setTopObstruction(height)
        media?.pdf?.setTopObstruction(height)
    }
}

/// The editor of a tab that shows, as a SwiftUI view. Each tab has an
/// editor of its own (`DocumentTab`); this puts the one that shows in
/// place and keeps it up to date with the settings. A split window has
/// two, one in each of its slots.
struct EditorView: NSViewRepresentable {
    let tab: DocumentTab
    /// Which of the window's two slots this is (`WindowTabs.Panel`).
    var slot = 0
    /// It shows the tab's preview, beside its text.
    var previewBeside = false
    let fontScale: Double
    /// The editor's font family (`EditorFont`), "" for SF Mono.
    let fontFamily: String
    let language: Language
    /// The document has no file yet.
    let isUntitled: Bool
    let wrapLines: Bool
    /// View ▸ Show Line Numbers.
    let lineNumbers: Bool
    /// Settings ▸ Editor ▸ Larger Markdown headings.
    let largerHeadings: Bool
    /// Settings ▸ Editor ▸ Indentation.
    let indent: IndentStyle
    let animation: EditorAnimation
    let arrival: TabEditorSlot.Arrival

    func makeNSView(context: Context) -> TabEditorSlot { TabEditorSlot(identity: slot) }

    func updateNSView(_ slot: TabEditorSlot, context: Context) {
        slot.arrival = arrival
        if previewBeside {
            tab.textPreview?.restyle()
            slot.showPreviewBeside(tab)
            return
        }
        let c = tab.controller
        c.setUntitled(isUntitled)
        c.setFont(family: fontFamily, scale: fontScale)
        c.setLanguage(language)
        c.setWrap(wrapLines)
        c.setLargerHeadings(largerHeadings)
        tab.container.showsLineNumbers = lineNumbers
        c.setDefaultIndent(indent)
        tab.container.textView.setAnimation(animation)
        c.setCrossfade(animation != .none)
        tab.largeViewer?.view.applyFont(family: fontFamily, scale: fontScale)
        tab.largeViewer?.view.setWrap(wrapLines)
        tab.largeViewer?.view.setLineNumbers(lineNumbers)
        tab.hexViewer?.view.applyFont(family: fontFamily, scale: fontScale)
        if tab.showsTextPreview { tab.textPreview?.restyle() }
        // (Now its font and wrapping are the settings', a position kept
        // for the file can be put back: in `show`.)
        c.configured = true
        slot.show(tab)
    }
}

/// Where a window shows the editor of a tab: the selected tab's, and in a
/// split window the one beside it in a second slot. Switching tabs swaps
/// the editor in the keyboard side's slot, at once (`WindowTabs.select`),
/// and SwiftUI's next update finds it done.
final class TabEditorSlot: NSView {
    private(set) weak var tab: DocumentTab?
    /// Which of its window's two slots this is (`WindowTabs.Panel.slot`).
    let identity: Int
    /// It shows its tab's preview beside the tab's text.
    private(set) var showsPreviewBeside = false

    init(identity: Int) {
        self.identity = identity
        super.init(frame: .zero)
        #if DEBUG || KIRI_SELFTEST
        Self.made += 1
        #endif
    }

    #if DEBUG || KIRI_SELFTEST
    /// How many slots have been made, for the self-test: a side opening
    /// makes one, and the side that stays keeps its own.
    static var made = 0
    #endif

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// How a file that arrives comes in: its text fades in on the paper,
    /// 240 ms rising 4 pt; with reduced motion the 140 ms fade alone; with
    /// Motion: Off at once. Done on the editor's layer, by Core Animation:
    /// it plays whether or not SwiftUI is drawing the window, and the
    /// editor takes clicks and drops all the while.
    enum Arrival { case rise, fade, none }
    var arrival = Arrival.rise

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window = window as? DocumentNSWindow else { return }
        window.register(self)
        guard let panel = window.tabs.panels.first(where: { $0.slot == identity }) else { return }
        if panel.preview { showPreviewBeside(panel.tab) } else { show(panel.tab) }
    }

    /// The tab's preview, beside its text: the paper until it is drawn.
    func showPreviewBeside(_ tab: DocumentTab) {
        showsPreviewBeside = true
        tab.arriving = false
        guard let preview = tab.textPreview, preview.isReady else {
            for view in subviews { view.removeFromSuperview() }
            self.tab = tab
            return
        }
        let view = preview.view
        guard self.tab !== tab || view.superview !== self else { return }
        for other in subviews where other !== view { other.removeFromSuperview() }
        self.tab = tab
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        if view.superview !== self { addSubview(view) }
    }

    func show(_ tab: DocumentTab) {
        showsPreviewBeside = false
        if let hex = tab.hexViewer {
            showLines(tab, hex.view)
            return
        }
        if let large = tab.largeViewer {
            showLines(tab, large.view)
            return
        }
        if let media = tab.mediaViewer {
            showMedia(tab, media.view)
            return
        }
        if tab.showsTextPreview, let preview = tab.textPreview {
            if preview.isReady {
                showPreview(tab, preview.view)
                return
            }
            // An SVG opening on its picture: the paper, until it is drawn.
            if tab.opensInPreview {
                for view in subviews { view.removeFromSuperview() }
                self.tab = tab
                tab.arriving = false
                return
            }
        }
        let editor = tab.container
        if self.tab !== tab || editor.superview !== self {
            for view in subviews where view !== editor { view.removeFromSuperview() }
            self.tab = tab
            editor.frame = bounds
            editor.autoresizingMask = [.width, .height]
            if editor.superview !== self {
                addSubview(editor)
                // A text view gives up the drags it takes when it leaves
                // its window, and doesn't take them back by itself.
                editor.textView.updateDragTypeRegistration()
            }
        }
        // Back where the file was the last time it was open, before its
        // text fades in there.
        if tab.controller.pendingPosition != nil, tab.controller.configured, bounds.height > 0 {
            editor.layoutSubtreeIfNeeded()
            tab.controller.applyPendingPosition()
        }
        if tab.arriving { arrive(tab) }
        guard !tab.installed, window != nil else { return }
        tab.installed = true
        LaunchTimer.editorShown()
        TabRestoration.windowShown()
        LanguageMenu.shared.windowShown()
        #if DEBUG || KIRI_SELFTEST
        SelfTest.run(textView: editor.textView)
        #endif
    }

    /// A large file's viewer, or the view of a file's bytes, goes in the
    /// editor's place. It doesn't fade in: nothing of them animates.
    private func showLines(_ tab: DocumentTab, _ view: NSView) {
        tab.arriving = false
        if self.tab !== tab || view.superview !== self {
            for other in subviews where other !== view { other.removeFromSuperview() }
            self.tab = tab
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            if view.superview !== self { addSubview(view) }
        }
        // (The slot may get its window only after it has the view.)
        if !tab.installed, window != nil {
            tab.installed = true
            LaunchTimer.editorShown()
            TabRestoration.windowShown()
            LanguageMenu.shared.windowShown()
            #if DEBUG || KIRI_SELFTEST
            if tab.hexViewer != nil { SelfTest.hexShown(tab) } else { SelfTest.largeFileShown(tab) }
            #endif
        }
    }

    /// A picture, a video, a PDF, a document or an archive goes in the editor's place
    /// (`MediaViewer`), and fades in as a file's text does.
    private func showMedia(_ tab: DocumentTab, _ view: NSView) {
        if self.tab !== tab || view.superview !== self {
            for other in subviews where other !== view { other.removeFromSuperview() }
            self.tab = tab
            view.frame = bounds
            view.autoresizingMask = [.width, .height]
            if view.superview !== self { addSubview(view) }
        }
        if tab.arriving { arrive(tab) }
        if !tab.installed, window != nil {
            tab.installed = true
            LaunchTimer.editorShown()
            TabRestoration.windowShown()
            LanguageMenu.shared.windowShown()
            #if DEBUG || KIRI_SELFTEST
            SelfTest.mediaShown(tab)
            #endif
        }
    }

    /// The preview goes in the editor's place (`TextPreview`).
    private func showPreview(_ tab: DocumentTab, _ view: NSView) {
        tab.arriving = false
        guard self.tab !== tab || view.superview !== self else { return }
        for other in subviews where other !== view { other.removeFromSuperview() }
        self.tab = tab
        view.frame = bounds
        view.autoresizingMask = [.width, .height]
        if view.superview !== self { addSubview(view) }
    }

    /// `tab`'s text fades in (`Arrival`).
    func arrive(_ tab: DocumentTab) {
        tab.arriving = false
        guard tab.largeViewer == nil, tab.hexViewer == nil else { return }
        let shown: NSView = tab.mediaViewer?.view ?? tab.container
        guard arrival != .none, shown.superview === self else { return }
        shown.wantsLayer = true
        guard let layer = shown.layer else { return }
        let rise = arrival == .rise
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let move = CABasicAnimation(keyPath: "transform.translation.y")
        // (Up is +y on the layer: it starts 4 pt low.)
        move.fromValue = -4
        move.toValue = 0
        let group = CAAnimationGroup()
        group.animations = rise ? [fade, move] : [fade]
        group.duration = rise ? Honey.medium : Honey.quick
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "kiriArrival")
        #if DEBUG || KIRI_SELFTEST
        arrivals += 1
        #endif
    }

    #if DEBUG || KIRI_SELFTEST
    /// How many arrivals have played here, for the self-test.
    private(set) var arrivals = 0
    #endif
}

/// Owns the text view's behaviour: loading text, tracking lines, the caret
/// position and the font.
final class EditorController: NSObject, NSTextViewDelegate, NSTextStorageDelegate {
    let model: EditorModel
    /// The tab this is the editor of.
    weak var tab: DocumentTab?
    private(set) weak var document: KiriDocument?
    private(set) weak var container: EditorContainerView?
    private var fontScale = 1.0
    private var fontFamily = ""
    /// The font and the paragraphs of the text (`updateLook`).
    private var font = NSFont.monospacedSystemFont(ofSize: Honey.editorFontSize, weight: .regular)
    private var paragraph = NSParagraphStyle.default
    /// What they were made for, besides the family and the scale.
    private(set) var look = EditorLook()
    /// The language of the text (`setLanguage`).
    private var textLanguage = Language.plainText
    /// The text has Hebrew or Arabic letters. (Only looked for in prose.)
    private var usesHebrewOrArabic = false
    /// Long lines wrap (`setWrap`).
    private var wraps = Prefs.wrapLines
    private var lineIndex = LineIndex()
    private var highlighter: SyntaxHighlighter?
    #if DEBUG || KIRI_SELFTEST
    /// All of the text is colored, not only what was on the screen.
    var hasAllColors: Bool { highlighter?.isFilled ?? true }
    var fillPauses: Int { highlighter?.fillPauses ?? 0 }
    #endif
    /// The longest line the document has had since it loaded (UTF-16
    /// units): it only grows, so the status bar's width does too.
    private var longestLine = 0
    /// The width of the text's container, where Kiri and not AppKit says
    /// how wide the text is (`updateUnwrappedWidth`).
    private var unwrappedWidth: CGFloat?
    private var indentWork: DispatchWorkItem?
    /// The text is another one than `Indentation.detected` was read from:
    /// loaded, or put in place of all there was.
    private var indentAfresh = true
    private var configLookup: Task<Void, Never>?
    /// Format Document at work (`EditorFormat.swift`).
    var formatting: Task<Void, Never>?
    /// `load` is putting the document's text in.
    private var loading = false
    /// For the first-run hint: nothing has been put in a document that
    /// opened empty, and it has no file.
    private var untouched = false
    private var isUntitled = false
    /// The document's undo manager: text edits registered here make the
    /// document dirty, and File ▸ Save cleans it.
    weak var undoManager: UndoManager? {
        didSet {
            let center = NotificationCenter.default
            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                center.removeObserver(self, name: name, object: nil)
                if let undoManager { center.addObserver(self, selector: #selector(undoneOrRedone), name: name, object: undoManager) }
            }
        }
    }
    /// The editor's text has an edit that `document.text` doesn't have yet.
    private var textIsAhead = false
    /// Where the document was the last time it was open, still to be
    /// scrolled to once the editor has a size (`FilePositions`). Anything
    /// that moves the caret on purpose first (`kiri file:12`, Go to Line,
    /// find) wins over it.
    var pendingPosition: FilePosition?
    /// `EditorView` has given the editor the settings' font and wrapping.
    var configured = false
    /// `restorePosition` is putting the selection back (any other change
    /// of the selection wins over the scroll still to be put back).
    var restoringSelection = false
    private var rememberWork: DispatchWorkItem?

    var currentLineIndex: LineIndex { lineIndex }

    init(model: EditorModel) {
        self.model = model
        super.init()
        model.controller = self
    }

    var textView: KiriTextView? { container?.textView }
    /// The line numbers beside the text.
    var gutter: LineNumberGutter? { container?.gutter }
    /// Git blame, made with the editor (`attach`).
    private(set) var blame: EditorBlame?
    /// The marks of the lines changed since the last commit (`attach`).
    private(set) var gitChanges: EditorChanges?
    /// Code folding (`attach`).
    private(set) var folding: EditorFolding?
    /// Expand Selection and Shrink Selection.
    private(set) lazy var selection = EditorSelection(controller: self)
    /// The parse of the text, for the parts that Expand Selection selects.
    var syntax: SyntaxHighlighter? { highlighter }

    func attach(_ view: EditorContainerView) {
        container = view
        view.textView.delegate = self
        view.textView.textStorage?.delegate = self
        highlighter = SyntaxHighlighter(textView: view.textView)
        blame = EditorBlame(model: model, gutter: view.blameGutter, controller: self)
        gitChanges = EditorChanges(model: model, gutter: view.gutter, controller: self)
        folding = EditorFolding(model: model, controller: self)
        view.gutter.folding = folding
        highlighter?.mayEnlargeHeadings = { [weak self] in self.map { $0.enlargesHeadings && !($0.unwrappedWidth != nil && $0.isLong) } ?? false }
        highlighter?.visibleParts = { [weak self] range in self?.folding?.folded.visibleParts(of: range) ?? [range] }
        view.onScroll = { [weak self, weak view] in
            self?.highlighter?.visibleRangeChanged()
            view?.textView.marksIfLoaded?.setNeedsUpdate()
            view?.textView.foldBadgesIfLoaded?.setNeedsUpdate()
            view?.textView.carets.update()
            // (The card was beside a line that has moved.)
            self?.blame?.hideCard()
            self?.gitChanges?.layoutChanged()
            self?.model.ai.layoutChanged()
            self?.positionChanged()
            self?.tab?.scrollSync.textMoved(byHand: false)
        }
        view.onSized = { [weak self] in self?.applyPendingPosition() }
        view.keepingPlace = { [weak self] in
            guard let self, pendingPosition == nil, textView?.textContainer?.widthTracksTextView == true,
                  let place = currentPosition(), !place.scrolledToTop else { return nil }
            return { [weak self] in
                guard let self, pendingPosition == nil else { return }
                pendingPosition = place
                applyPendingPosition()
            }
        }
        view.onLiveScroll = { [weak self] in
            self?.model.statusRest.activity()
            self?.tab?.scrollSync.textMoved(byHand: true)
        }
        view.onPointer = { [weak self] point, size in self?.model.statusRest.pointerMoved(to: point, in: size) }
        // (The file that loads next, so that the look is made once.)
        if let tab { textLanguage = tab.document.detectedLanguage }
        applyFont()
    }

    /// Shows `document`'s text: in a new tab, and when the document
    /// reads its file again (File ▸ Revert to Saved), which it says here.
    func load(_ document: KiriDocument) {
        guard let textView, let storage = textView.textStorage else { return }
        // Carets are of the text that goes.
        textView.carets.leave()
        endFormatting()
        model.ai.close(focusEditor: false)
        // An indentation picked, or given by a folder, was the other file's.
        if self.document !== document { model.indentation = Indentation(setting: Prefs.indent) }
        if let old = self.document, old !== document, old.editor === self { old.editor = nil }
        // The direction too (`restore` puts the one kept for this file back).
        // The text gets its look with its characters: all of it at once costs
        // nothing, while a change of a text with colors does.
        if self.document !== document {
            if model.direction != .automatic { model.direction = .automatic }
            textLanguage = document.detectedLanguage
        }
        self.document = document
        let text = document.text
        usesHebrewOrArabic = textLanguage.isProse && TextDirection.usesHebrewOrArabic(text)
        if wantedLook != look { updateLook() }
        document.editor = self
        // (The text of a file on a host may still be on its way.)
        textView.isEditable = document.remote?.isReady != false
        pendingPosition = nil
        // The storage delegate fills the index in from this edit: replacing
        // everything (old length) with `text`.
        lineIndex = LineIndex(storage.string)
        folding?.textWillBeReplaced()
        loading = true
        storage.beginEditing()
        storage.setAttributedString(NSAttributedString(string: text, attributes: textAttributes))
        storage.endEditing()
        loading = false
        longestLine = lineIndex.longestLine
        updateUnwrappedWidth()
        updateReserve()
        indentAfresh = true
        detectIndent()
        readEditorConfig()
        untouched = storage.length == 0
        updateStartHint()
        textView.setSelectedRange(NSRange(location: 0, length: 0))
        textView.undoManager?.removeAllActions()
        assert(lineIndex.length == storage.length, "line index out of sync")
        container?.gutter.lineIndex = lineIndex
        container?.blameGutter.lineIndex = lineIndex
        container?.updateGutterWidth()
        highlighter?.textReplaced()
        folding?.textReplaced()
        updateCaret()
        tab?.previewTextChanged()
        // (Revert to Saved too: what git says of the file's text.)
        blame?.documentChanged(document)
        gitChanges?.documentChanged(document)
    }

    /// Another document takes this editor (the preview tab going from
    /// file to file): what `EditorView` does for a new one, in its order,
    /// and from the file's first line (`DocumentTab.replaceDocument` then
    /// puts it back where it was the last time it was open).
    func show(_ document: KiriDocument) {
        guard self.document !== document else { return }
        // The line asked for was a line of the other file, and what the
        // palette listed was listed for it.
        model.goToLine.documentReplaced()
        model.palette.documentReplaced()
        undoManager = document.undoManager
        setUntitled(document.place == nil)
        load(document)
        let language = document.detectedLanguage
        if model.language != language { model.language = language }
        setLanguage(language)
        if let scroll = textView?.enclosingScrollView {
            scrollOrigin = NSPoint(x: 0, y: -scroll.contentInsets.top)
        }
    }

    func setLanguage(_ language: Language) {
        if language.isProse, !textLanguage.isProse, let text = textView?.string { usesHebrewOrArabic = TextDirection.usesHebrewOrArabic(text) }
        textLanguage = language
        // (Before the colors: they come to a text that has none then.)
        lookMayHaveChanged()
        tab?.largeViewer?.directionChanged()
        highlighter?.setLanguage(language)
        folding?.setLanguage(language)
        if model.indentation.language != language.indent { model.indentation.language = language.indent }
    }

    /// Settings ▸ Editor ▸ Larger Markdown headings.
    private var enlargesHeadings = Prefs.largerHeadings

    func setLargerHeadings(_ on: Bool) {
        guard on != enlargesHeadings else { return }
        enlargesHeadings = on
        highlighter?.headingsChanged()
    }

    func setCrossfade(_ on: Bool) { highlighter?.crossfade = on }

    // MARK: Font

    func setFont(family: String, scale: Double) {
        guard scale != fontScale || family != fontFamily else { return }
        // The line at the top stays at the top (a pinch changes the size
        // many times a second).
        keepingLine {
            fontScale = scale
            fontFamily = family
            applyFont()
        }
    }

    private func keepingLine(_ change: () -> Void) {
        let place = textView?.window != nil ? currentPosition() : nil
        let side = look.lines == .rightToLeft
        change()
        guard var place, pendingPosition == nil else { return }
        // (From the other side, the start of the lines.)
        if side != (look.lines == .rightToLeft) { place.scrollX = 0 }
        // (The head of the text has room above its first line.)
        guard !place.scrolledToTop else { return }
        pendingPosition = place
        applyPendingPosition()
    }

    var textAttributes: [NSAttributedString.Key: Any] {
        [.font: font, .foregroundColor: SyntaxHighlighter.fgColor, .paragraphStyle: paragraph]
    }

    // MARK: Direction

    /// View ▸ Text Direction. Kept with the file, as its position is.
    func setDirection(_ direction: TextDirection) {
        guard direction != model.direction else { return }
        model.direction = direction
        lookMayHaveChanged()
        tab?.largeViewer?.directionChanged()
        positionChanged()
        tab?.window?.invalidateRestorableState()
    }

    private var wantedLook: EditorLook {
        EditorLook(lines: model.direction.lines(in: textLanguage), wraps: wraps, systemLetters: textLanguage.isProse && usesHebrewOrArabic)
    }

    /// The direction, the language or Wrap Lines may be another: the text
    /// takes the look for that, if it is another look.
    private func lookMayHaveChanged() {
        if wantedLook != look { keepingLine(applyFont) }
    }

    /// Makes the font and the paragraphs, and gives them to what is typed.
    private func updateLook() {
        guard let textView else { return }
        look = wantedLook
        let plain = EditorFont.font(fontFamily, size: Honey.editorFontSize * fontScale)
        font = look.systemLetters ? EditorFont.withSystemLetters(plain) : plain
        paragraph = look.paragraph
        textView.font = font
        textView.textFont = font
        textView.typingAttributes = textAttributes
        textView.defaultParagraphStyle = paragraph
        highlighter?.systemLetters = look.systemLetters
        highlighter?.baseFont = font
        highlighter?.boldFont = EditorFont.font(fontFamily, size: font.pointSize, weight: .bold)
    }

    /// Text that comes with a look of its own takes this text's: what an
    /// undo puts back is as it was when it was deleted, and the direction,
    /// the language or the font may have changed since. (The colors, and the
    /// fonts of a text that has any, are the highlighter's.)
    nonisolated func textStorage(_ textStorage: NSTextStorage, willProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters), editedRange.length > 0 else { return }
        nonisolated(unsafe) let textStorage = textStorage
        MainActor.assumeIsolated {
            guard !loading else { return }
            if textLanguage.isProse, !usesHebrewOrArabic,
               TextDirection.usesHebrewOrArabic(textStorage.mutableString.substring(with: editedRange)) {
                usesHebrewOrArabic = true
                // (The first of them: after this edit, all of the text takes the font.)
                DispatchQueue.main.async { [weak self] in self?.lookMayHaveChanged() }
            }
            var others: [NSRange] = []
            textStorage.enumerateAttributes(in: editedRange, options: []) { old, range, _ in
                let isOther = old[.paragraphStyle] as? NSParagraphStyle != paragraph
                    || textLanguage == .plainText && (old[SyntaxHighlighter.originalFont] ?? old[.font]) as? NSFont != font
                if isOther { others.append(range) }
            }
            for range in others {
                textStorage.addAttribute(.paragraphStyle, value: paragraph, range: range)
                if textLanguage == .plainText { textStorage.addAttribute(.font, value: font, range: range) }
            }
        }
    }

    private func applyFont() {
        guard let textView, let storage = textView.textStorage else { return }
        updateLook()
        let attrs = textAttributes
        if storage.length > 0 {
            storage.beginEditing()
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
            storage.endEditing()
        }
        highlighter?.invalidateColors()
        updateUnwrappedWidth()
        container?.gutter.font = EditorFont.gutterFont(fontFamily, size: max(9, 11 * fontScale))
        container?.blameGutter.font = .systemFont(ofSize: max(9, 11 * fontScale))
        container?.updateGutterWidth()
    }

    // MARK: Edits and the caret

    func undoManager(for view: NSTextView) -> UndoManager? { undoManager }

    func textView(_ textView: NSTextView, willChangeSelectionFromCharacterRanges old: [NSValue], toCharacterRanges new: [NSValue]) -> [NSValue] {
        guard let folding, old.count == 1, new.count == 1 else { return new }
        return [NSValue(range: folding.passing(from: old[0].rangeValue, to: new[0].rangeValue))]
    }

    nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                                 range editedRange: NSRange, changeInLength delta: Int) {
        guard editedMask.contains(.editedCharacters) else { return }
        nonisolated(unsafe) let textStorage = textStorage
        MainActor.assumeIsolated {
            let old = editedRange.location..<(editedRange.location + editedRange.length - delta)
            let inserted = (textStorage.string as NSString).substring(with: editedRange)
            let before = lineIndex
            if old.upperBound <= lineIndex.length {
                lineIndex.replace(range: old, with: inserted)
                highlighter?.didEdit(SyntaxEdit(old: old, newLength: editedRange.length, before: before, after: lineIndex),
                                     old: old, newLength: editedRange.length)
            } else {
                lineIndex = LineIndex(textStorage.string)
                highlighter?.textReplaced()
            }
            highlighter?.typed(in: editedRange, of: textStorage)
            container?.gutter.lineIndex = lineIndex
            container?.blameGutter.lineIndex = lineIndex
            container?.updateGutterWidth()
            if !loading {
                folding?.edited(old: old, newLength: editedRange.length, addsLine: inserted.contains("\n"))
                textIsAhead = true
                documentEdited(editedRange)
                blame?.edited(before: before, after: lineIndex, old: old, new: editedRange, lineCount: gitLineCount)
                gitChanges?.edited()
            }
            highlighter?.lastEdit = editedRange
            selection.textEdited()
            textView?.carets.textEdited(old: old, newLength: editedRange.length)
            model.find.textEdited(old: old, newLength: editedRange.length)
        }
    }

    func textDidChange(_ notification: Notification) {
        if let textView { document?.text = textView.string }
        textIsAhead = false
        updateCaret()
        model.statusRest.activity()
    }

    /// NSTextView (TextKit 2, macOS 27) undoes and redoes typing without
    /// `textDidChange`: the document would keep, and save, the text from
    /// before.
    @objc private func undoneOrRedone(_ notification: Notification) {
        guard textIsAhead, let textView else { return }
        textDidChange(Notification(name: NSText.didChangeNotification, object: textView))
    }

    // MARK: What the status bar and the first-run hint follow

    /// The document's text changed in `range` (of the new text), by typing,
    /// pasting, a drop, undo or a command.
    private func documentEdited(_ range: NSRange) {
        endFormatting()
        // An edit keeps a preview tab: it is the person's file now.
        PreviewTabs.keep(tab)
        document?.remote?.edited()
        // An edit made while a preview shows (a menu command,
        // undo) shows the text it changed.
        if tab?.showsTextPreview == true { tab?.setTextPreview(false) }
        // The preview beside the text follows it.
        tab?.textChangedBesidePreview()
        // What's new goes with it too, as the hint does, and so does the
        // question for feedback.
        WhatsNew.shared.edited(model)
        FeedbackAsk.shared.edited(model)
        model.ai.edited()
        // The first-run hint goes with the first character and stays gone.
        if untouched {
            untouched = false
            updateStartHint()
        }
        let lines = lineIndex.line(at: range.location)...lineIndex.line(at: NSMaxRange(range))
        for line in lines { longestLine = max(longestLine, lineIndex.range(ofLine: line).count) }
        updateUnwrappedWidth(edited: lines)
        updateReserve()
        // The indentation is read from the head of the text: once typing
        // pauses, or a key needs it.
        if range.length == lineIndex.length { indentAfresh = true }
        indentWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.detectIndent() }
        indentWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.indentPause, execute: work)
    }

    static let indentPause = 0.3

    /// The model hears of it only when a number of digits changes.
    private func updateReserve() {
        let reserve = StatusText.Reserve(lineCount: lineIndex.lineCount, longestLine: longestLine, length: lineIndex.length)
        if reserve != model.positionReserve { model.positionReserve = reserve }
    }

    // MARK: Indentation

    /// One level of the file's indentation as its text is now: what Tab,
    /// ⇧Tab, Shift Right and Shift Left put in or take away.
    var indent: IndentStyle {
        if indentWork != nil { detectIndent() }
        return model.indentation.style
    }

    private func detectIndent() {
        indentWork?.cancel()
        indentWork = nil
        guard let storage = textView?.textStorage else { return }
        let detected = IndentStyle.detect(in: storage.string)
        var indentation = model.indentation
        if indentAfresh { indentation.detected = detected } else { indentation.textEdited(shows: detected) }
        indentAfresh = false
        if indentation != model.indentation { model.indentation = indentation }
    }

    /// All of the text may be another now: what was known of it is old.
    func readIndentAfresh() {
        indentAfresh = true
        detectIndent()
    }

    /// Kiri just indented or outdented with `style`: the text is still
    /// indented with that, however wide a step the lines now show.
    func didIndent(with style: IndentStyle) {
        // (Nothing to outdent: no edit.)
        guard indentWork != nil else { return }
        indentAfresh = false
        if model.indentation.detected == nil, model.indentation.picked == nil { model.indentation.detected = style }
    }

    /// The setting, for a file that nothing else decides for.
    func setDefaultIndent(_ indent: IndentStyle) {
        if model.indentation.setting != indent { model.indentation.setting = indent }
    }

    /// Looks for what .editorconfig files say of the document's file, off
    /// the main thread: when it opens or moves, and when its editor gets
    /// the keyboard (one may have changed). Not for a file on a host.
    func readEditorConfig() {
        configLookup?.cancel()
        guard let document, document.holdsText, let file = document.fileURL else {
            if model.indentation.config != EditorConfig.Indent() { model.indentation.config = EditorConfig.Indent() }
            return
        }
        configLookup = Task { [weak self] in
            let config = await Self.editorConfig(for: file)
            guard let self, !Task.isCancelled, self.document === document, document.fileURL == file,
                  self.model.indentation.config != config else { return }
            self.model.indentation.config = config
        }
    }

    @concurrent private nonisolated static func editorConfig(for file: URL) async -> EditorConfig.Indent {
        EditorConfig.indent(for: file)
    }

    // MARK: Git blame

    /// Shows or hides the blame column (`EditorBlame` decides).
    func setBlameColumn(_ shown: Bool) { container?.showsBlame = shown }

    /// How many lines git counts in the text (none after a final newline).
    var gitLineCount: Int {
        let string = (textView?.string ?? "") as NSString
        let endsWithNewline = string.length > 0 && string.character(at: string.length - 1) == 0x0A
        return GitBlame.lineCount(of: lineIndex, endsWithNewline: endsWithNewline)
    }

    func scrollCaretIntoView() {
        guard let textView else { return }
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    func setUntitled(_ untitled: Bool) {
        guard untitled != isUntitled else { return }
        isUntitled = untitled
        updateStartHint()
    }

    private func updateStartHint() {
        let shows = untouched && isUntitled
        if shows != model.showsStartHint { model.showsStartHint = shows }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        if !restoringSelection, !loading { pendingPosition = nil }
        folding?.selectionChanged()
        selection.selectionChanged()
        blame?.caretMoved()
        // (A text that is being loaded moves the selection about: `load`
        // says where the caret is, once, at its end.)
        if !loading { updateCaret() }
        model.find.selectionChanged()
        positionChanged()
    }

    /// The selection or the scroll changed: the document's position is
    /// noted once they rest (`FilePositions`).
    private func positionChanged() {
        guard !loading, document?.place != nil else { return }
        rememberWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rememberPosition() }
        rememberWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.rememberPause, execute: work)
    }

    static let rememberPause = 0.5

    private func updateCaret() {
        guard let textView else { return }
        let sel = textView.selectedRange()
        let line = lineIndex.line(at: sel.location)
        let lineStart = lineIndex.starts[line]
        model.line = line + 1
        // Columns count characters, not UTF-16 units.
        model.column = CharacterCount.characters(of: textView.string as NSString, in: lineStart..<sel.location) + 1
        model.selectedLength = sel.length
        model.lineCount = lineIndex.lineCount
        container?.gutter.currentLine = line
        container?.blameGutter.currentLine = line
        textView.highlightsCurrentLine = sel.length == 0
        model.ai.selectionChanged()
    }

    // MARK: Commands

    /// Edit ▸ Multi-Line Editing and Add Caret Above and Below. Nothing
    /// where no text is edited (a large file, a picture, a preview).
    func toggleMultiLine() { if canEditText { textView?.carets.toggleMode() } }
    func addCaret(_ step: MultiCaret.Step) { if canEditText { textView?.carets.add(step) } }

    /// The tab shows its text to edit: no large file, no picture, no preview.
    private var canEditText: Bool {
        guard let tab else { return false }
        return tab.document.holdsText && !tab.showsTextPreview
    }

    /// Edit ▸ Expand Selection and Shrink Selection.
    func expandSelection() { selection.expand() }
    func shrinkSelection() { selection.shrink() }

    /// Not with several carets, and not while an input method composes.
    var canSelectBySteps: Bool {
        guard canEditText, let textView else { return false }
        return textView.carets.several == nil && textView.selectedRanges.count == 1 && !textView.hasMarkedText()
    }

    /// Wraps long lines at the editor's edge, or scrolls sideways.
    func setWrap(_ wrap: Bool) {
        guard let textView, let container = textView.textContainer, let scroll = textView.enclosingScrollView,
              container.widthTracksTextView != wrap else { return }
        wraps = wrap
        container.widthTracksTextView = wrap
        scroll.hasHorizontalScroller = !wrap
        if wrap {
            unwrappedWidth = nil
            self.container?.unwrappedWidth = nil
            textView.isHorizontallyResizable = false
            container.size = NSSize(width: scroll.contentSize.width, height: .greatestFiniteMagnitude)
            textView.frame.size.width = scroll.contentSize.width
        } else {
            updateUnwrappedWidth()
        }
        lookMayHaveChanged()
        highlighter?.visibleRangeChanged()
    }

    /// From this many lines on, Kiri says how wide the text is while its
    /// lines don't wrap (`updateUnwrappedWidth`).
    static let ownWidthLines = 5000
    private var isLong: Bool { lineIndex.lineCount >= Self.ownWidthLines }
    /// Also in a short text from right to left: AppKit's container has no
    /// right edge that its lines could start from.
    private var needsOwnWidth: Bool { isLong || look.lines == .rightToLeft }

    /// Lines that don't wrap: how wide the text is. AppKit finds that out
    /// by laying out every line, again after each key, which takes seconds
    /// and gigabytes in a long text. There Kiri adds the letters of each
    /// line up instead (`LineWidth`), as all have one width.
    /// - Parameter edited: the lines that changed, nil for another text or
    ///   font. An edit only makes the text wider.
    private func updateUnwrappedWidth(edited: ClosedRange<Int>? = nil) {
        guard let textView, let layout = textView.textContainer, !layout.widthTracksTextView,
              let text = textView.textStorage?.string as NSString? else { return }
        var lines = 0...(lineIndex.lineCount - 1)
        if let edited {
            guard unwrappedWidth != nil || needsOwnWidth else { return }
            if unwrappedWidth != nil { lines = edited }
        } else {
            unwrappedWidth = nil
        }
        container?.startsAtRight = look.lines == .rightToLeft
        guard unwrappedWidth != nil || needsOwnWidth else {
            textView.isHorizontallyResizable = true
            layout.size = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
            container?.unwrappedWidth = nil
            return
        }
        let letter = ("0" as NSString).size(withAttributes: [.font: font]).width
        let range = lineIndex.starts[lines.lowerBound]..<lineIndex.range(ofLine: lines.upperBound).upperBound
        var widest = LineWidth.widest(in: text, range: range, letter: letter, tabStop: textView.tabStop)
        // (A long text has no larger headings.)
        if textLanguage == .markdown, !isLong { widest *= SyntaxRun.scale(ofLevel: 1) }
        // (Room for the caret after the last letter, and for rounding.)
        let width = (widest + 2 * letter + 2 * layout.lineFragmentPadding).rounded(.up)
        guard width > unwrappedWidth ?? 0 else { return }
        unwrappedWidth = width
        textView.isHorizontallyResizable = false
        layout.size = NSSize(width: width, height: .greatestFiniteMagnitude)
        container?.unwrappedWidth = width + 2 * textView.textContainerInset.width
        // (Also when it is the same width as before: the size above isn't the view's.)
        if look.lines == .rightToLeft { container?.fitUnwrappedWidth() }
    }

    /// (A PDF's pages, which Go to Line goes to.)
    var lineCount: Int { tab?.mediaViewer?.pdf?.pageCount ?? tab?.largeViewer?.file.lineCount ?? lineIndex.lineCount }

    /// Where a 1-based line (and column) is in the text.
    private func caret(line: Int, column: Int) -> NSRange {
        let l = min(max(line, 1), lineIndex.lineCount) - 1
        let lineRange = lineIndex.range(ofLine: l)
        return NSRange(location: min(lineRange.lowerBound + max(0, column - 1), lineRange.upperBound), length: 0)
    }

    /// Moves the caret to a 1-based line (and column) and scrolls to it.
    func goTo(line: Int, column: Int = 1) {
        // Bytes have no lines: Go to Line goes to an offset there.
        if tab?.hexViewer != nil { return }
        // A picture has no lines; a PDF has pages.
        if let media = tab?.mediaViewer {
            guard let pdf = media.pdf else { return }
            pdf.go(toPage: line - 1)
            focus()
            return
        }
        if let large = tab?.largeViewer?.view {
            large.mark(line: nil)
            large.goTo(line: line - 1, column: column - 1)
            large.window?.makeFirstResponder(large)
            return
        }
        guard let textView else { return }
        pendingPosition = nil
        let r = caret(line: line, column: column)
        textView.setSelectedRange(r)
        textView.scrollRangeToVisible(r)
        textView.window?.makeFirstResponder(textView)
    }

    /// Moves the caret to a 1-based line and column of the text, which
    /// scrolls only if that isn't in sight, and gives the text the keyboard.
    func goToWord(line: Int, column: Int) {
        guard let textView else { return }
        pendingPosition = nil
        let r = caret(line: line, column: column)
        textView.setSelectedRange(r)
        reveal(r)
        textView.window?.makeFirstResponder(textView)
    }

    /// Go to Line's preview: the caret on that line and the line in sight
    /// and marked (a pulse, or a steady band without motion), while the
    /// keyboard stays in the Go to Line field.
    func previewLine(_ line: Int, column: Int = 1) {
        if tab?.hexViewer != nil { return }
        if let media = tab?.mediaViewer {
            media.pdf?.go(toPage: line - 1)
            return
        }
        if let large = tab?.largeViewer?.view {
            large.goTo(line: line - 1, column: column - 1)
            large.mark(line: line - 1)
            return
        }
        guard let textView else { return }
        pendingPosition = nil
        let r = caret(line: line, column: column)
        textView.setSelectedRange(r)
        reveal(r)
        textView.marks.showLine(true, pulse: textView.animation == .full)
    }

    /// Replaces `range` with `string` as one undoable edit (find and
    /// replace). False when the text view refuses the edit.
    func replaceText(in range: NSRange, with string: String, actionName: String) -> Bool {
        guard let textView, let storage = textView.textStorage, NSMaxRange(range) <= storage.length,
              textView.shouldChangeText(in: range, replacementString: string) else { return false }
        // Its own undo step, not part of the typing before it.
        textView.breakUndoCoalescing()
        storage.replaceCharacters(in: range, with: NSAttributedString(string: string, attributes: textAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName(actionName)
        return true
    }

    /// Tab, with one caret: the lines go one level in when the selection
    /// holds whole lines, else the spaces to the next level (or a tab) are
    /// typed. False when the text view is to do it.
    func insertTab() -> Bool {
        guard let textView, textView.isEditable, !textView.hasMarkedText(), let storage = textView.textStorage,
              lineIndex.length == storage.length else { return false }
        let selection = textView.selectedRange()
        if selection.length == 0, let markdown, markdown.isEmptyItem(at: selection.location) {
            // (With no item before it there is nothing to go into.)
            if let edit = markdown.nesting(at: selection.location, deeper: true, indent: indent) { make(edit) }
            return true
        }
        let caret = MultiCaret(anchor: selection.location, head: NSMaxRange(selection))
        let text = MultiCaret.Document(text: storage.string as NSString, lines: lineIndex, tabWidth: textView.tabColumns)
        if caret.tabIndentsLines(in: text) {
            shiftLines(right: true)
            return true
        }
        let style = indent
        guard let typed = caret.tabbing(indent: style, in: text)?.edits.edits.first?.text else { return false }
        textView.insertText(typed, replacementRange: NSRange(location: NSNotFound, length: 0))
        didIndent(with: style)
        return true
    }

    // MARK: Lists and quotes in Markdown

    /// What the keys do in a Markdown file's lists and quotes; nil in any
    /// other file, with the setting off, and while an input method composes.
    /// Made at a key that asks for it: nothing is kept between two keys.
    var markdown: MarkdownEditing? { Prefs.smartMarkdown ? markdownText : nil }

    /// The same whatever the setting is, for the commands that the person
    /// asks for (Bold, Italic).
    private var markdownText: MarkdownEditing? {
        guard model.language.id == Language.markdown.id, let textView, textView.isEditable,
              !textView.hasMarkedText(), let storage = textView.textStorage, lineIndex.length == storage.length else { return nil }
        return MarkdownEditing(text: storage.string as NSString, lines: lineIndex)
    }

    /// Return, with one caret: goes on with the list or the quote it is in,
    /// or ends it. False when it is only a line break.
    func continueMarkup() -> Bool {
        guard let textView, let edit = markdown?.newline(replacing: selectedBounds(textView))
        else { return false }
        if edit.text.hasPrefix("\n") {
            // Typed, so what is typed after it is one undo with it.
            textView.breakUndoCoalescing()
            textView.insertText(edit.text, replacementRange: NSRange(edit.range))
        } else {
            make(edit)
        }
        return true
    }

    /// ⇧Tab in an item with no text: it goes out of the one it is in. False
    /// when it is in none, or is something else.
    func outdentItem() -> Bool {
        guard let textView else { return false }
        if textView.carets.several != nil { return textView.carets.nestItems(deeper: false) }
        let selection = textView.selectedRange()
        guard selection.length == 0, let markdown, markdown.isEmptyItem(at: selection.location),
              let edit = markdown.nesting(at: selection.location, deeper: false, indent: indent) else { return false }
        make(edit)
        return true
    }

    /// Backspace, with one caret right after a list marker or a ">".
    func deleteMarkup() -> Bool {
        guard let textView, textView.selectedRange().length == 0,
              let markup = markdown?.markup(before: textView.selectedRange().location) else { return false }
        make(TextEdit(markup, ""))
        return true
    }

    /// Paste of a web address over selected text: a link.
    func pasteLink() -> Bool {
        guard let textView, textView.selectedRange().length > 0, let markdown,
              let pasted = textView.carets.board.string(forType: .string) else { return false }
        let selection = selectedBounds(textView)
        guard let link = markdown.link(selection, to: pasted) else { return false }
        make(TextEdit(selection, link), "Paste")
        return true
    }

    /// Format ▸ Bold and Italic: the marks around the selected text or the
    /// caret's word, or away from it, as one step of undo.
    func toggleEmphasis(_ emphasis: MarkdownEditing.Emphasis) {
        guard canEditText, let textView, let markdown = markdownText else { return }
        let name = emphasis == .bold ? KiriCommands.boldTitle : KiriCommands.italicTitle
        if textView.carets.toggleEmphasis(emphasis, in: markdown, name) { return }
        let selection = selectedBounds(textView)
        guard let change = MultiCaret(anchor: selection.lowerBound, head: selection.upperBound).emphasizing(emphasis, in: markdown),
              let edit = change.edits.joined(in: textView.string as NSString),
              replaceText(in: NSRange(edit.range), with: edit.text, actionName: name) else { return }
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(change.carets.main.range))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    private func selectedBounds(_ textView: NSTextView) -> Range<Int> {
        let range = textView.selectedRange()
        return range.location..<NSMaxRange(range)
    }

    /// Makes `edit` as one step of undo, and leaves the caret after it.
    private func make(_ edit: TextEdit, _ actionName: String = "Typing") {
        guard let textView, replaceText(in: NSRange(edit.range), with: edit.text, actionName: actionName) else { return }
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(location: edit.range.lowerBound + edit.text.utf16.count, length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// ⌘] / ⌘[, Tab with whole lines selected and ⇧Tab: indents or outdents
    /// every line the selection touches, as one undoable edit, with the
    /// file's own indent (a tab, or its spaces).
    func shiftLines(right: Bool) {
        guard tab?.document.holdsText != false, let textView, let storage = textView.textStorage else { return }
        // As the status bar names it.
        let style = indent
        defer { didIndent(with: style) }
        if textView.carets.shiftLines(right: right, indent: style) { return }
        let ns = storage.string as NSString
        let sel = textView.selectedRange()
        // A selection that ends at a line start doesn't take that line along.
        var probe = sel
        if probe.length > 0, ns.character(at: NSMaxRange(probe) - 1) == 0x0A { probe.length -= 1 }
        let block = ns.lineRange(for: probe)
        let old = ns.substring(with: block)
        let unit = style.unit
        let width = style.width

        var lines = old.components(separatedBy: "\n")
        let endsWithNewline = old.hasSuffix("\n")
        if endsWithNewline { lines.removeLast() }
        var firstDelta = 0
        for i in lines.indices {
            let line = lines[i]
            var delta = 0
            if right {
                // Blank lines stay blank, unless the caret is on one.
                guard !line.isEmpty || lines.count == 1 else { continue }
                lines[i] = unit + line
                delta = (unit as NSString).length
            } else if line.hasPrefix("\t") {
                lines[i] = String(line.dropFirst())
                delta = -1
            } else {
                let spaces = min(width, line.prefix { $0 == " " }.count)
                lines[i] = String(line.dropFirst(spaces))
                delta = -spaces
            }
            if i == 0 { firstDelta = delta }
        }
        let new = lines.joined(separator: "\n") + (endsWithNewline ? "\n" : "")
        guard new != old, textView.shouldChangeText(in: block, replacementString: new) else { return }
        // Its own undo step, not part of the typing before it.
        textView.breakUndoCoalescing()
        storage.replaceCharacters(in: block, with: NSAttributedString(string: new, attributes: textAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName(right ? "Shift Right" : "Shift Left")

        let newLength = (new as NSString).length
        if sel.length == 0 {
            textView.setSelectedRange(NSRange(location: max(block.location, sel.location + firstDelta), length: 0))
        } else {
            textView.setSelectedRange(NSRange(location: block.location, length: newLength - (endsWithNewline ? 1 : 0)))
        }
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    /// ⌘/: comments the lines the selection touches (or the caret's), or
    /// uncomments them if every one that isn't blank is commented
    /// (`CommentToggle`), in the language's own way. One undoable edit;
    /// the selection stays on the text it was on.
    func toggleComment() {
        guard tab?.document.holdsText != false, let textView, let storage = textView.textStorage, let syntax = model.language.comment else { return }
        if textView.carets.toggleComment(syntax) { return }
        let ns = storage.string as NSString
        let sel = textView.selectedRange()
        // A selection that ends at a line start doesn't take that line along.
        var probe = sel
        if probe.length > 0, ns.character(at: NSMaxRange(probe) - 1) == 0x0A { probe.length -= 1 }
        let block = ns.lineRange(for: probe)
        let old = ns.substring(with: block)
        let inBlock = (sel.location - block.location)..<(NSMaxRange(sel) - block.location)
        guard let result = CommentToggle.toggle(old, syntax: syntax, selection: inBlock), result.text != old,
              textView.shouldChangeText(in: block, replacementString: result.text) else { return }
        // Its own undo step, not part of the typing before it.
        textView.breakUndoCoalescing()
        storage.replaceCharacters(in: block, with: NSAttributedString(string: result.text, attributes: textAttributes))
        textView.didChangeText()
        textView.undoManager?.setActionName("Toggle Comment")
        textView.setSelectedRange(NSRange(location: block.location + result.selection.lowerBound, length: result.selection.count))
        textView.scrollRangeToVisible(textView.selectedRange())
    }

    func focus() {
        if let hex = tab?.hexViewer?.view {
            hex.window?.makeFirstResponder(hex)
            return
        }
        if let large = tab?.largeViewer?.view {
            large.window?.makeFirstResponder(large)
            return
        }
        if let media = tab?.mediaViewer {
            media.view.window?.makeFirstResponder(media.keyView)
            return
        }
        if let tab, tab.showsTextPreview, let view = tab.textPreview?.keyView, view.window != nil {
            view.window?.makeFirstResponder(view)
            return
        }
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }
}
