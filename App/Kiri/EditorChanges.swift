import AppKit
import KiriKit
import SwiftUI

// Git changes: for a file in a git repository, the gutter marks the lines
// that differ from the last commit (HEAD), right of the line numbers:
// added, changed, and where lines were deleted. Clicking a mark (or View ▸
// Show Change) opens a peek under the change with the lines as committed
// and a Revert button; View ▸ Next Change and Previous Change go from one
// to the next. It is the editor's own text that is compared, so the marks
// follow typing before anything is saved. On for every file in a
// repository (View ▸ Git Changes turns it off for all).

/// The change marks of one tab's editor: the committed copy of the file,
/// from git once per file (and again when Kiri comes back to the front: a
/// commit made in a terminal), compared with the text as it is edited.
final class EditorChanges {
    private let model: EditorModel
    private let gutter: LineNumberGutter
    private weak var controller: EditorController?
    /// How the text differs from its commit; nil for a file with none.
    private(set) var changes: GitChanges? {
        didSet {
            gutter.changes = changes
            let has = changes?.isEmpty == false
            if model.hasGitChanges != has { model.hasGitChanges = has }
        }
    }
    /// The committed text's lines; nil when the file has no commit.
    private var original: [String]?
    private var file: URL?
    private var lookup: Task<Void, Never>?
    private var diffTask: Task<Void, Never>?
    private var diffQueued = false
    /// Bumped by every edit and every new look: an answer is used only if
    /// nothing came after it.
    private var generation = 0
    private var shown = EditorChanges.isOn
    /// Putting a change back: the edit it makes leaves the peek to it.
    private var reverting = false
    let peek = ChangePeek()
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var defaultsObserver: NSObjectProtocol?

    /// View ▸ Git Changes, for every window.
    static var isOn: Bool { UserDefaults.standard.object(forKey: Prefs.gitChangesKey) as? Bool ?? true }
    /// A text up to this long (UTF-16) is compared at once after each
    /// edit; a longer one off the main thread, once typing pauses.
    static let compareAtOnce = 300_000
    static let typingPause = 0.25

    init(model: EditorModel, gutter: LineNumberGutter, controller: EditorController) {
        self.model = model
        self.gutter = gutter
        self.controller = controller
        gutter.onChangeClicked = { [weak self] change in self?.clicked(change) }
        peek.onRevert = { [weak self] in self?.revertPeeked() }
        peek.onNext = { [weak self] in self?.goToChange(next: true) }
        peek.onPrevious = { [weak self] in self?.goToChange(next: false) }
        peek.onClose = { [weak self] in self?.hidePeek() }
        // A commit made in a terminal shows when Kiri comes back to the front.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                  object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.preferenceChanged() }
        }
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        defaultsObserver.map(NotificationCenter.default.removeObserver)
        lookup?.cancel()
        diffTask?.cancel()
    }

    // MARK: The file

    /// The tab shows a document, or its file moved (Save As), or it was read
    /// again: its commit is looked for again.
    func documentChanged(_ document: KiriDocument?) {
        file = document?.holdsText == true && document?.holdsLongText == false ? document?.fileURL?.standardizedFileURL : nil
        original = nil
        changes = nil
        hidePeek()
        reload()
    }

    /// Asks git for the file's committed copy.
    func reload() {
        lookup?.cancel()
        guard shown, let file else { return }
        lookup = Task { [weak self] in
            let committed = await GitRunner.committed(file)
            guard let self, !Task.isCancelled, self.file == file else { return }
            switch committed {
            case .text(let text):
                let lines = GitChanges.lines(of: text)
                guard lines != self.original else { return }
                self.original = lines
                self.compare()
            case .none:
                // New, untracked or no repository: nothing to mark.
                self.original = nil
                self.changes = nil
                self.hidePeek()
            }
            #if DEBUG || KIRI_SELFTEST
            // -KiriChangesPeek <line>: the peek of that line's change, for a picture.
            let line = UserDefaults.standard.integer(forKey: "KiriChangesPeek")
            if line > 0, let change = self.changes?.change(onLine: line - 1) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.showPeek(change) }
            }
            #endif
        }
    }

    private func preferenceChanged() {
        let on = Self.isOn
        guard on != shown else { return }
        shown = on
        if on {
            reload()
        } else {
            lookup?.cancel()
            diffTask?.cancel()
            original = nil
            changes = nil
            hidePeek()
        }
    }

    // MARK: Comparing

    /// The text changed (`EditorController`'s storage delegate).
    func edited() {
        guard original != nil else { return }
        generation += 1
        if !reverting { hidePeek() }
        guard let length = controller?.textView?.string.utf16.count else { return }
        if length <= Self.compareAtOnce {
            // Once the edits of this turn are in (an undo can make several).
            guard !diffQueued else { return }
            diffQueued = true
            DispatchQueue.main.async { [weak self] in
                self?.diffQueued = false
                self?.compare()
            }
        } else {
            diffTask?.cancel()
            let asked = generation
            diffTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.typingPause))
                guard let self, !Task.isCancelled, asked == self.generation else { return }
                self.compare()
            }
        }
    }

    /// Compares the text now with the commit: at once for a text of a
    /// usual size, off the main thread for a long one.
    private func compare() {
        guard let original, let text = controller?.textView?.string else { return }
        diffTask?.cancel()
        generation += 1
        if text.utf16.count <= Self.compareAtOnce {
            changes = GitChanges(originalLines: original, lines: GitChanges.lines(of: text))
            return
        }
        let asked = generation
        diffTask = Task { [weak self] in
            let result = await Self.difference(original, text)
            guard let self, !Task.isCancelled, asked == self.generation else { return }
            self.changes = result
        }
    }

    @concurrent private nonisolated static func difference(_ original: [String], _ text: String) async -> GitChanges {
        GitChanges(originalLines: original, lines: GitChanges.lines(of: text))
    }

    /// The marks for the text as it is now: nil while the text has another
    /// number of lines than the marks were made for (mid-edit).
    private var current: GitChanges? {
        guard let changes, let index = controller?.currentLineIndex, changes.lineCount == index.lineCount else { return nil }
        return changes
    }

    // MARK: Moving and the peek

    private func clicked(_ change: GitChange) {
        if peek.change == change {
            hidePeek()
        } else {
            showPeek(change)
        }
    }

    /// View ▸ Show Change: the peek of the caret's line's change, or of the
    /// next one below it; again, the peek goes.
    func togglePeekAtCaret() {
        if peek.isShown {
            hidePeek()
            return
        }
        guard let changes = current, let line = controller?.model.line,
              let change = changes.change(onLine: line - 1) ?? changes.change(after: line - 1) else { return }
        showPeek(change, announce: true)
    }

    /// View ▸ Next Change and Previous Change: the caret to the change below
    /// or above it (round to the first or last), and the peek with it if
    /// it shows.
    func goToChange(next: Bool) {
        guard let changes = current, let textView = controller?.textView, let index = controller?.currentLineIndex else { return }
        // From the peek's change, when it shows; else from the caret's line.
        let from = peek.change?.anchorLine ?? (controller?.model.line ?? 1) - 1
        guard let change = next ? changes.change(after: from) : changes.change(before: from) else { return }
        // (A deletion's line is the one above the gap, where its mark is.)
        let line = min(change.anchorLine, index.lineCount - 1)
        textView.setSelectedRange(NSRange(location: index.starts[line], length: 0))
        textView.scrollRangeToVisible(textView.selectedRange())
        if peek.isShown {
            showPeek(change, announce: true)
        } else {
            announce(summary(of: change, in: changes))
        }
    }

    /// View ▸ Revert Change: the peek's change, or the caret's line's.
    func revertAtCaret() {
        if peek.isShown {
            revertPeeked()
            return
        }
        guard let changes = current, let line = controller?.model.line, let change = changes.change(onLine: line - 1) else { return }
        revert(change)
    }

    private func revertPeeked() {
        guard let change = peek.change else { return }
        revert(change)
    }

    /// Puts the change's lines back as they were committed, as one edit
    /// that Undo takes back.
    func revert(_ change: GitChange) {
        guard let changes = current, changes.changes.contains(change), let textView = controller?.textView,
              let storage = textView.textStorage, let index = controller?.currentLineIndex else { return }
        let (range, text) = changes.revert(change, in: index)
        let ns = NSRange(location: range.lowerBound, length: range.count)
        guard textView.shouldChangeText(in: ns, replacementString: text) else { return }
        reverting = true
        storage.replaceCharacters(in: ns, with: NSAttributedString(string: text, attributes: textView.typingAttributes))
        textView.didChangeText()
        reverting = false
        textView.undoManager?.setActionName("Revert Change")
        textView.breakUndoCoalescing()
        textView.setSelectedRange(NSRange(location: min(range.lowerBound, (textView.string as NSString).length), length: 0))
        Telemetry.track("git_change_revert", ["kind": change.kind.rawValue])
        hidePeek()
        compare()
        announce("Reverted. \(Self.kindName(change.kind)) lines are as committed.")
    }

    func showPeek(_ change: GitChange, announce spoken: Bool = false) {
        guard let changes = current, let container = controller?.container else { return }
        let position = (changes.changes.firstIndex(of: change) ?? 0) + 1
        let content = ChangePeekContent(change: change, original: changes.originalText(of: change), position: position,
                                        count: changes.changes.count, font: container.textView.textFont)
        gutter.peekChange = change
        peek.show(content, in: container, below: bottom(of: change))
        if spoken { announce(content.spoken) }
    }

    /// Escape, the close button, an edit, another file.
    func hidePeek() {
        gutter.peekChange = nil
        peek.hide()
    }

    /// The text scrolled or was laid out again: the peek stays under its change.
    func layoutChanged() {
        guard let change = peek.change, let container = controller?.container else { return }
        guard current?.changes.contains(change) == true else {
            hidePeek()
            return
        }
        // (Far from the viewport it isn't measured, which would move the
        // text: the peek waits on the side where its change is.)
        let offset = currentLineOffset(of: change), clip = container.scrollView.contentView.bounds
        if let visible = container.textView.visibleCharacters(), !visible.range.isEmpty,
           offset < visible.range.lowerBound - Self.peekReach || offset > visible.range.upperBound + Self.peekReach {
            peek.place(in: container, below: offset < visible.range.lowerBound ? clip.minY - 10_000 : clip.maxY)
            return
        }
        peek.place(in: container, below: bottom(of: change))
    }

    /// How far out of the viewport, in UTF-16 units, a change still has its
    /// peek placed by where it is: the peek is taller than a line.
    private static let peekReach = 2000

    private func currentLineOffset(of change: GitChange) -> Int {
        guard let index = controller?.currentLineIndex else { return 0 }
        return index.starts[max(0, min(change.lastLine, index.lineCount - 1))]
    }

    /// Where the peek goes, in the text view: below the change's last line
    /// (for a deletion, the line above the gap).
    private func bottom(of change: GitChange) -> CGFloat {
        guard let textView = controller?.textView, let index = controller?.currentLineIndex,
              let tlm = textView.textLayoutManager else { return 0 }
        let line = min(change.lastLine, index.lineCount - 1)
        let length = index.length
        let endsWithNewline = length > 0 && (textView.string as NSString).character(at: length - 1) == 0x0A
        let isExtraLine = endsWithNewline && line == index.lineCount - 1
        // (The empty line after a final newline is the last paragraph's extra line.)
        let offset = isExtraLine ? max(index.starts[line] - 1, 0) : index.starts[line]
        guard let location = tlm.location(tlm.documentRange.location, offsetBy: offset) else { return 0 }
        tlm.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = tlm.textLayoutFragment(for: location) else { return 0 }
        let lines = fragment.textLineFragments
        var last = lines.last
        if !isExtraLine, lines.count > 1, let extra = lines.last, extra.characterRange.length == 0 {
            last = lines[lines.count - 2]
        }
        let frame = fragment.layoutFragmentFrame
        return textView.textContainerOrigin.y + frame.minY + (last?.typographicBounds.maxY ?? frame.height)
    }

    // MARK: Words

    static func kindName(_ kind: GitChange.Kind) -> String {
        switch kind {
        case .added: "Added"
        case .modified: "Changed"
        case .deleted: "Deleted"
        }
    }

    private func summary(of change: GitChange, in changes: GitChanges) -> String {
        let position = (changes.changes.firstIndex(of: change) ?? 0) + 1
        return "\(ChangePeekContent.title(change)), change \(position) of \(changes.changes.count)"
    }

    private func announce(_ text: String) {
        guard let textView = controller?.textView else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

// MARK: - The marks

extension LineNumberGutter {
    /// Room right of the numbers for the marks (`requiredWidth` keeps it).
    static let markWidth = 3.0
    /// The marks are at the gutter's right edge, this far in.
    static let markInset = 3.0

    /// The marks for the visible lines: a bar beside each line added
    /// (solid) or changed (with a gap at each end, so it reads apart from
    /// an added one without its color), and a wedge between the lines
    /// where lines were deleted.
    func drawChanges(_ visible: [(line: Int, top: CGFloat, height: CGFloat)], dirtyRect: NSRect) {
        guard let changes, !changes.isEmpty, changes.lineCount == lineIndex.lineCount else { return }
        for (i, row) in visible.enumerated() {
            // A wrapped line's mark goes down to the next line's top.
            let bottom = i + 1 < visible.count ? visible[i + 1].top : row.top + row.height
            let rect = NSRect(x: 0, y: row.top, width: bounds.width, height: bottom - row.top)
            guard rect.intersects(dirtyRect) else { continue }
            for change in changes.changes where change.shows(onLine: row.line) {
                draw(change, line: row.line, in: rect)
            }
        }
    }

    private func draw(_ change: GitChange, line: Int, in rect: NSRect) {
        let wide = change == peekChange || change == hoveredChange
        let width = wide ? Self.markWidth + 2 : Self.markWidth
        let x = bounds.width - Self.markInset - width
        switch change.kind {
        case .added, .modified:
            let first = line == change.lines.lowerBound, last = line == change.lines.upperBound - 1
            var bar = NSRect(x: x, y: rect.minY, width: width, height: rect.height)
            if change.kind == .modified {
                // Changed lines: rounded ends with a little room, one bar per change.
                if first { bar.origin.y += 2; bar.size.height -= 2 }
                if last { bar.size.height -= 2 }
            }
            NSColor.honey(change.kind == .added ? Honey.ok : Honey.accentInk).setFill()
            let radius = change.kind == .modified && (first || last) ? width / 2 : 0
            NSBezierPath(roundedRect: bar, xRadius: radius, yRadius: radius).fill()
        case .deleted:
            // A wedge pointing at the text, on the line between: below the
            // anchor line, or above the first line when they were at the top.
            let y = change.lines.lowerBound == 0 ? rect.minY : rect.maxY
            let size = wide ? 6.0 : 5.0
            let path = NSBezierPath()
            path.move(to: NSPoint(x: bounds.width - Self.markInset - size - 1, y: y - size))
            path.line(to: NSPoint(x: bounds.width - Self.markInset + 1, y: y))
            path.line(to: NSPoint(x: bounds.width - Self.markInset - size - 1, y: y + size))
            path.close()
            NSColor.honey(Honey.danger).setFill()
            path.fill()
        }
    }

    /// The change on the line at `point` (the whole row is the target, not
    /// only the mark).
    func change(at point: NSPoint) -> GitChange? {
        guard let changes, changes.lineCount == lineIndex.lineCount else { return nil }
        return line(at: point).flatMap(changes.change(onLine:))
    }

    /// The line at `point`, with all of its height when it is wrapped.
    func line(at point: NSPoint) -> Int? {
        let rows = visibleRows()
        for (i, row) in rows.enumerated() {
            let bottom = i + 1 < rows.count ? rows[i + 1].top : row.top + row.height
            if point.y >= row.top, point.y < bottom { return row.line }
        }
        return nil
    }

    /// The lines that show: number, top and height.
    func visibleRows() -> [(line: Int, top: CGFloat, height: CGFloat)] {
        var rows: [(line: Int, top: CGFloat, height: CGFloat)] = []
        textView?.forEachVisibleLine(lineIndex: lineIndex) { line, top, height, _ in rows.append((line, top, height)) }
        return rows
    }
}

// MARK: - The peek

/// What the peek shows of a change.
struct ChangePeekContent: Equatable {
    let change: GitChange
    /// The lines as committed (none for an addition).
    let original: [String]
    /// Which change it is, of how many.
    let position: Int
    let count: Int
    var fontName: String
    var fontSize: CGFloat

    init(change: GitChange, original: [String], position: Int, count: Int, font: NSFont?) {
        self.change = change
        self.original = original
        self.position = position
        self.count = count
        fontName = font?.fontName ?? ""
        fontSize = font?.pointSize ?? CGFloat(Honey.editorFontSize)
    }

    /// "Changed: lines 4–6", "Added: line 9", "Deleted: 2 lines after line 3".
    static func title(_ change: GitChange) -> String {
        let name = EditorChanges.kindName(change.kind)
        let first = change.lines.lowerBound + 1, last = change.lines.upperBound
        switch change.kind {
        case .added, .modified:
            return first == last ? "\(name): line \(first)" : "\(name): lines \(first)–\(last)"
        case .deleted:
            let n = change.original.count
            let lines = n == 1 ? "1 line" : "\(n) lines"
            return change.lines.lowerBound == 0 ? "\(name): \(lines) before line 1" : "\(name): \(lines) after line \(change.lines.lowerBound)"
        }
    }

    var title: String { Self.title(change) }

    /// What the committed lines are, said above them.
    var originalLabel: String {
        change.kind == .added ? "New since the last commit. Revert takes these lines out."
            : original.count == 1 ? "The line as committed" : "The \(original.count) lines as committed"
    }

    /// What VoiceOver says when the peek opens.
    var spoken: String {
        var parts = ["\(title), change \(position) of \(count)", originalLabel]
        if !original.isEmpty { parts.append(original.prefix(20).joined(separator: ". ")) }
        return parts.joined(separator: ". ")
    }
}

@Observable final class ChangePeekModel {
    var content: ChangePeekContent?
    var width = 400.0
    /// Bumped by a theme change, so the colors are looked up again.
    var theme = 0
}

/// The peek: a card under a change, over the text below it, with the lines
/// as committed and Revert. It moves with the text (`place`) and goes with
/// Escape, an edit or the close button.
final class ChangePeek {
    let model = ChangePeekModel()
    private var layer: ChangePeekLayer?
    private var host: NSHostingView<ChangePeekView>?
    private var measured: (content: ChangePeekContent, width: Double, height: CGFloat)?
    nonisolated(unsafe) private var themeObserver: NSObjectProtocol?
    var onRevert: (() -> Void)?
    var onNext: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onClose: (() -> Void)?

    var isShown: Bool { host?.superview != nil && model.content != nil }
    var change: GitChange? { isShown ? model.content?.change : nil }
    var frame: NSRect { host?.frame ?? .zero }

    /// Room left and right of it, in the text's column.
    static let margin = 8.0

    init() {
        themeObserver = NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) {
            [weak self] _ in
            MainActor.assumeIsolated { self?.model.theme += 1 }
        }
    }

    deinit { themeObserver.map(NotificationCenter.default.removeObserver) }

    func show(_ content: ChangePeekContent, in container: EditorContainerView, below y: CGFloat) {
        let wasShown = isShown
        let opening = !wasShown || model.content?.change != content.change
        model.content = content
        let layer = self.layer ?? makeLayer()
        let host = self.host ?? makeHost(in: layer)
        if layer.superview !== container {
            layer.removeFromSuperview()
            layer.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(layer, positioned: .above, relativeTo: container.scrollView)
            // Over the text, whatever the window and the line numbers do.
            let scroll = container.scrollView
            NSLayoutConstraint.activate([
                layer.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
                layer.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
                layer.topAnchor.constraint(equalTo: scroll.topAnchor),
                layer.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            ])
        }
        place(in: container, below: y)
        if opening { arrive(host) }
    }

    /// Under `y` (in the text view), as the text is scrolled now.
    func place(in container: EditorContainerView, below y: CGFloat) {
        guard layer != nil, let host else { return }
        let scroll = container.scrollView
        let visible = scroll.contentView.bounds
        // In the text's column, clear of the scroller.
        let width = max(min(scroll.frame.width - 2 * Self.margin - 8, 760), 220)
        model.width = width
        host.frame.size = NSSize(width: width, height: height(width: width))
        host.frame.origin = NSPoint(x: Self.margin, y: y - visible.minY + 2)
    }

    /// How tall it is at `width`, as laid out (the shown view is sized by
    /// hand, so it can't say).
    private func height(width: Double) -> CGFloat {
        guard let content = model.content else { return 0 }
        if let measured, measured.content == content, measured.width == width { return measured.height }
        let probe = ChangePeekModel()
        probe.content = content
        probe.width = width
        let height = NSHostingView(rootView: ChangePeekView(model: probe, revert: {}, next: {}, previous: {}, close: {})).fittingSize.height
        measured = (content, width, height)
        return height
    }

    /// It comes in with a quick fade and a small drop; with less motion the
    /// fade alone, with Motion off at once. (Its text is readable at once.)
    private func arrive(_ host: NSView) {
        let motion = Self.motion
        guard !motion.off else {
            host.alphaValue = 1
            return
        }
        let end = host.frame.origin
        host.alphaValue = 0
        if !motion.reduced { host.setFrameOrigin(NSPoint(x: end.x, y: end.y - 4)) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Honey.quick
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            host.animator().alphaValue = 1
            if !motion.reduced { host.animator().setFrameOrigin(end) }
        }
    }

    func hide() {
        guard isShown else { return }
        layer?.removeFromSuperview()
        model.content = nil
    }

    private static var motion: HoneyMotion {
        let level = UserDefaults.standard.string(forKey: Prefs.motionKey).flatMap(HoneyMotionLevel.init(rawValue:)) ?? .system
        return HoneyMotion(HoneyAppearance(motion: level), systemReduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func makeLayer() -> ChangePeekLayer {
        let layer = ChangePeekLayer(frame: .zero)
        self.layer = layer
        return layer
    }

    private func makeHost(in layer: ChangePeekLayer) -> NSHostingView<ChangePeekView> {
        let view = ChangePeekView(model: model, revert: { [weak self] in self?.onRevert?() },
                                  next: { [weak self] in self?.onNext?() }, previous: { [weak self] in self?.onPrevious?() },
                                  close: { [weak self] in self?.onClose?() })
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        layer.addSubview(host)
        layer.peek = host
        self.host = host
        return host
    }
}

/// Where the peek is, over the editor's text: as big as the scroll view,
/// cutting off what goes past it, and taking only the clicks on the peek.
final class ChangePeekLayer: NSView {
    weak var peek: NSView?

    override init(frame: NSRect) {
        super.init(frame: frame)
        clipsToBounds = true
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let peek, peek.frame.contains(convert(point, from: superview)) else { return nil }
        return super.hitTest(point)
    }
}

struct ChangePeekView: View {
    let model: ChangePeekModel
    let revert: () -> Void
    let next: () -> Void
    let previous: () -> Void
    let close: () -> Void

    /// Lines shown before the list scrolls.
    static let shownLines = 12

    var body: some View {
        if let content = model.content {
            // (Drawn again with a theme's colors when the theme changes.)
            card(content).frame(width: model.width, alignment: .topLeading).id(model.theme)
        }
    }

    private func color(_ kind: GitChange.Kind) -> Color {
        switch kind {
        case .added: .honeyOK
        case .modified: .honeyAccentInk
        case .deleted: .honeyDanger
        }
    }

    private func icon(_ kind: GitChange.Kind) -> String {
        switch kind {
        case .added: "plus"
        case .modified: "pencil"
        case .deleted: "minus"
        }
    }

    private func card(_ content: ChangePeekContent) -> some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.card.value, style: .continuous)
        let kind = content.change.kind
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: icon(kind))
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(color(kind))
                    .frame(width: 18, height: 18)
                    .background(color(kind).opacity(0.14), in: Circle())
                    .accessibilityHidden(true)
                Text(content.title)
                    .font(.honey(.subheadline, weight: .bold))
                    .foregroundStyle(Color.honeyFg)
                Text("\(content.position) of \(content.count)")
                    .font(.honey(.footnote))
                    .foregroundStyle(Color.honeyMuted)
                    .monospacedDigit()
                Spacer(minLength: 8)
                Button(action: previous) { Image(systemName: "chevron.up") }
                    .buttonStyle(ChangePeekIconStyle())
                    .help(Keys.help("Previous change", .previousChange))
                    .accessibilityLabel("Previous Change")
                Button(action: next) { Image(systemName: "chevron.down") }
                    .buttonStyle(ChangePeekIconStyle())
                    .help(Keys.help("Next change", .nextChange))
                    .accessibilityLabel("Next Change")
                Button(action: revert) {
                    Label("Revert", systemImage: "arrow.uturn.backward")
                        .font(.honey(.footnote, weight: .bold))
                }
                .buttonStyle(ChangePeekRevertStyle())
                .help(Keys.help("Put these lines back as they were committed", .revertChange))
                Button(action: close) { Image(systemName: "xmark") }
                    .buttonStyle(ChangePeekIconStyle())
                    .help("Close (Escape)")
                    .accessibilityLabel("Close")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            Rectangle().fill(Color.honeyLine).frame(height: 1)
            Text(content.originalLabel)
                .font(.honey(.caption))
                .foregroundStyle(Color.honeyMuted)
                .padding(.horizontal, 12)
                .padding(.top, 6)
                .padding(.bottom, content.original.isEmpty ? 8 : 4)
            if !content.original.isEmpty {
                lines(content)
            }
        }
        .background(Color.honeySurface, in: shape)
        .overlay(alignment: .leading) {
            // The change's color down its edge, as in the gutter.
            UnevenRoundedRectangle(topLeadingRadius: Honey.Radius.card.value, bottomLeadingRadius: Honey.Radius.card.value)
                .fill(color(kind))
                .frame(width: 3)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(Color.honeyLine))
        .compositingGroup()
        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        .padding(.bottom, 12)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.title)
    }

    private func lines(_ content: ChangePeekContent) -> some View {
        let font = NSFont(name: content.fontName, size: content.fontSize) ?? .monospacedSystemFont(ofSize: content.fontSize, weight: .regular)
        let lineHeight = ceil((font.ascender - font.descender + font.leading) * 1.18)
        let shown = min(content.original.count, Self.shownLines)
        return ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(content.original.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("−").foregroundStyle(Color.honeyDanger).accessibilityHidden(true)
                        Text(line.isEmpty ? " " : line)
                            .foregroundStyle(Color.honeyFg)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(Font(font))
                    .frame(height: lineHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .textSelection(.enabled)
        }
        .scrollIndicators(content.original.count > Self.shownLines ? .automatic : .never)
        .frame(height: CGFloat(shown) * lineHeight + 8)
        .background(Color.honeyDanger.opacity(0.07))
        .accessibilityLabel(content.originalLabel)
    }
}

/// The peek's small round buttons.
private struct ChangePeekIconStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10.5, weight: .bold))
            .foregroundStyle(Color.honeyMuted)
            .frame(width: 22, height: 22)
            .background(Color.honeySurface2.opacity(configuration.isPressed ? 1 : hovering ? 0.8 : 0), in: Circle())
            .contentShape(Circle())
            .onHover { hovering = $0 }
    }
}

/// Revert: the peek's one action, in amber.
private struct ChangePeekRevertStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Color.honeyAccentFg)
            .padding(.horizontal, 10)
            .frame(height: 22)
            .background(Color.honeyAccent.opacity(configuration.isPressed ? 0.8 : hovering ? 0.92 : 1), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}
