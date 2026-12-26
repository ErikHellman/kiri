import AppKit
import KiriKit
import SwiftUI

// Git blame: who last changed each line, in a column left of the line
// numbers (View ▸ Git Blame, the top bar's button), and the commit in a
// card beside the line the pointer rests on (or the caret's, View ▸ Show
// Blame for Line). Each tab has its own: on for one file leaves the others
// as they are. Only for a file in a git repository, and only while it is
// on does Kiri run git.

/// The blame column of one tab's editor: finds the file's repository, asks
/// git (`GitRunner`) when the column shows, keeps the lines lined up as the
/// text is edited and asks again once typing pauses.
final class EditorBlame {
    private let model: EditorModel
    let gutter: BlameGutter
    let card = BlameCard()
    private weak var controller: EditorController?
    /// What git said, lined up with the text; nil until it has.
    private(set) var blame: GitBlame? {
        didSet { gutter.blame = blame }
    }
    /// The file blamed, and the folder of its repository.
    private var file: URL?
    private var repository: URL?
    private var lookup: Task<Void, Never>?
    private var run: Task<Void, Never>?
    private var again: DispatchWorkItem?
    /// Bumped by every edit and every new run: a run's answer is used only
    /// if nothing came after it.
    private var generation = 0
    /// Whole commit messages, by hash, as the card asked for them.
    private var messages: [String: String] = [:]
    private var messageTask: Task<Void, Never>?
    /// The card shows the caret's line, asked for by the keyboard: it
    /// follows the answer if git is still running.
    private var cardForCaret = false
    private var hoverWork: DispatchWorkItem?
    nonisolated(unsafe) private var activeObserver: NSObjectProtocol?
    nonisolated(unsafe) private var resignObserver: NSObjectProtocol?
    #if DEBUG || KIRI_SELFTEST
    private var selfTestCardLine: Int?
    #endif

    /// The pointer rests this long on a line before its card shows.
    static let hoverDelay = 0.45
    /// Git is asked again this long after the last key.
    static let typingPause = 0.8

    init(model: EditorModel, gutter: BlameGutter, controller: EditorController) {
        self.model = model
        self.gutter = gutter
        self.controller = controller
        gutter.onHover = { [weak self] line in self?.hovered(line) }
        // A commit made in a terminal shows when Kiri comes back to the front.
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if self?.model.showsBlame == true { self?.reload() } }
        }
        // The card goes when another app comes to the front. (Not the
        // panel's `hidesOnDeactivate`, which would keep it from showing
        // at all in a launch that isn't the front app.)
        resignObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hideCard() }
        }
    }

    deinit {
        activeObserver.map(NotificationCenter.default.removeObserver)
        resignObserver.map(NotificationCenter.default.removeObserver)
        lookup?.cancel()
        run?.cancel()
        messageTask?.cancel()
    }

    // MARK: The file

    /// The tab shows a document, or its file moved (Save As): look for its
    /// repository, and blame it again if the column shows.
    func documentChanged(_ document: KiriDocument?) {
        let url = document?.holdsText == true && document?.holdsLongText == false ? document?.fileURL?.standardizedFileURL : nil
        lookup?.cancel()
        stop()
        blame = nil
        messages = [:]
        file = url
        repository = nil
        guard let url else {
            setAvailable(false)
            return
        }
        lookup = Task { [weak self] in
            let root = await Self.repository(of: url)
            guard let self, !Task.isCancelled, self.file == url else { return }
            self.repository = root
            self.setAvailable(root != nil)
            #if DEBUG || KIRI_SELFTEST
            // -KiriBlameShow YES: the column on, for a picture; with
            // -KiriBlameCard <line>, that line's card too.
            if root != nil, UserDefaults.standard.bool(forKey: "KiriBlameShow"), !self.model.showsBlame {
                self.setShown(true)
                let line = UserDefaults.standard.integer(forKey: "KiriBlameCard")
                if line > 0 { self.selfTestCardLine = line - 1 }
                return
            }
            #endif
            if root != nil, self.model.showsBlame { self.reload() }
        }
    }

    /// The folder of the repository `file` is in, when there is a git to ask.
    @concurrent private nonisolated static func repository(of file: URL) async -> URL? {
        guard GitRunner.executable() != nil else { return nil }
        return GitRepository.root(containing: file)
    }

    private func setAvailable(_ available: Bool) {
        if model.blameAvailable != available { model.blameAvailable = available }
        updateColumn()
    }

    // MARK: On and off

    /// View ▸ Git Blame and the top bar's button.
    func setShown(_ shown: Bool) {
        guard shown != model.showsBlame else { return }
        model.showsBlame = shown
        Telemetry.track("git_blame", ["on": shown])
        if shown {
            reload()
        } else {
            stop()
            blame = nil
        }
        updateColumn()
    }

    private func updateColumn() {
        controller?.setBlameColumn(model.showsBlame && model.blameAvailable)
        if !(model.showsBlame && model.blameAvailable) { hideCard() }
    }

    private func stop() {
        again?.cancel()
        run?.cancel()
        messageTask?.cancel()
        hideCard()
    }

    /// Asks git now.
    func reload() {
        again?.cancel()
        run?.cancel()
        guard model.showsBlame, model.blameAvailable, let file, var source = controller?.document?.blameSource,
              let text = controller?.textView?.string else { return }
        // The editor's own text: the document's copy follows it only once
        // the text view says it changed, which an undo may not have yet.
        source.text = text
        generation += 1
        let asked = generation
        run = Task { [weak self] in
            let outcome = await GitRunner.blame(file, source: source)
            guard let self, !Task.isCancelled, asked == self.generation, self.file == file else { return }
            switch outcome {
            case .blame(let blame):
                self.blame = blame
            case .notCommitted:
                self.blame = GitBlame(uncommittedLines: self.controller?.gitLineCount ?? 0)
            case .failed:
                // No column for a file git can't blame.
                self.blame = nil
                self.setAvailable(false)
            }
            if self.cardForCaret { self.showCardForCaret() }
            #if DEBUG || KIRI_SELFTEST
            if let line = self.selfTestCardLine {
                self.selfTestCardLine = nil
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self.showCard(line: line) }
            }
            #endif
        }
    }

    // MARK: Edits

    /// The text changed (`EditorController`'s storage delegate): the lines
    /// the edit touched aren't committed, the ones after it move, and git
    /// is asked again once typing pauses.
    func edited(before: LineIndex, after: LineIndex, old: Range<Int>, new: NSRange, lineCount: Int) {
        guard model.showsBlame else { return }
        generation += 1
        run?.cancel()
        hideCard()
        if var blame {
            blame.edited(first: before.line(at: old.lowerBound), oldLast: before.line(at: old.upperBound),
                         newLast: after.line(at: NSMaxRange(new)), lineCount: lineCount)
            self.blame = blame
        }
        again?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.reload() }
        again = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.typingPause, execute: work)
    }

    // MARK: The card

    private func hovered(_ line: Int?) {
        hoverWork?.cancel()
        guard let line else {
            if !cardForCaret { hideCard() }
            return
        }
        cardForCaret = false
        // Already showing one: the next line's at once.
        if card.isShown {
            showCard(line: line)
            return
        }
        let work = DispatchWorkItem { [weak self] in self?.showCard(line: line) }
        hoverWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hoverDelay, execute: work)
    }

    /// View ▸ Show Blame for Line: the card for the caret's line, turning
    /// the column on first if it is off.
    func showCardForCaret() {
        guard model.blameAvailable else { return }
        if !model.showsBlame { setShown(true) }
        // (Scrolling hides a card: first.)
        if blame != nil { controller?.scrollCaretIntoView() }
        cardForCaret = true
        guard blame != nil, let line = controller?.model.line else { return }
        showCard(line: line - 1, announce: true)
    }

    private func showCard(line: Int, announce: Bool = false) {
        guard let commit = blame?.commit(forLine: line), let rect = gutter.rect(ofLine: line),
              let window = gutter.window else { return }
        gutter.cardLine = line
        let anchor = window.convertToScreen(gutter.convert(rect, to: nil))
        let message = messages[commit.hash]
        card.show(BlameCardContent(commit: commit, message: message), beside: anchor,
                  columnRight: window.convertToScreen(gutter.convert(gutter.bounds, to: nil)).maxX, in: window)
        if announce {
            NSAccessibility.post(element: gutter, notification: .announcementRequested,
                                 userInfo: [.announcement: BlameCardContent(commit: commit, message: message).spoken,
                                            .priority: NSAccessibilityPriorityLevel.high.rawValue])
        }
        if message == nil, !commit.isUncommitted, let repository { loadMessage(commit, in: repository) }
    }

    private func loadMessage(_ commit: BlameCommit, in repository: URL) {
        messageTask?.cancel()
        messageTask = Task { [weak self] in
            let message = await GitRunner.message(commit.hash, in: repository)
            guard let self, !Task.isCancelled, let message else { return }
            self.messages[commit.hash] = message
            self.card.update(BlameCardContent(commit: commit, message: message))
        }
    }

    /// Escape, a scroll, an edit, the pointer leaving.
    func hideCard() {
        hoverWork?.cancel()
        cardForCaret = false
        gutter.cardLine = nil
        card.hide()
    }

    /// The caret moved: a card the keyboard asked for goes.
    func caretMoved() {
        if cardForCaret { hideCard() }
    }
}

/// The blame column: each line's author and email, cut short to fit, left
/// of the line numbers.
final class BlameGutter: NSView {
    weak var textView: KiriTextView?
    var lineIndex = LineIndex() {
        didSet { needsDisplay = true }
    }
    var blame: GitBlame? {
        didSet {
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    var font = NSFont.systemFont(ofSize: 11) {
        didSet { needsDisplay = true }
    }
    var currentLine = 0 {
        didSet {
            guard currentLine != oldValue else { return }
            needsDisplay = true
            updateAccessibilityValue()
        }
    }
    /// The line the pointer is over, and the one whose card shows.
    private var hoveredLine: Int? {
        didSet { if hoveredLine != oldValue { needsDisplay = true } }
    }
    var cardLine: Int? {
        didSet { if cardLine != oldValue { needsDisplay = true } }
    }
    /// The pointer came to rest over a line, or left the column (nil).
    var onHover: ((Int?) -> Void)?
    private var trackingArea: NSTrackingArea?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("Git blame")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    /// How wide it is in an editor `available` points wide: room for a
    /// name and an email at the gutter's size, never more than a third.
    func width(in available: CGFloat) -> CGFloat {
        let ideal = ceil(font.pointSize * 17.5)
        return max(min(ideal, floor(available * 0.3)), min(ideal, 72))
    }

    /// Whether the blame matches the text (it doesn't mid-edit or while
    /// git is asked about a text that changed its number of lines).
    private var usableBlame: GitBlame? {
        guard let blame, let textView else { return nil }
        let string = textView.string as NSString
        let endsWithNewline = string.length > 0 && string.character(at: string.length - 1) == 0x0A
        guard lineIndex.length == string.length,
              GitBlame.lineCount(of: lineIndex, endsWithNewline: endsWithNewline) == blame.lineCount else { return nil }
        return blame
    }

    override func draw(_ dirtyRect: NSRect) {
        // The edge between it and the line numbers.
        NSColor.honey(Honey.line).setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill()
        guard let textView, let blame = usableBlame else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let attrs: (NSColor) -> [NSAttributedString.Key: Any] = {
            [.font: self.font, .foregroundColor: $0, .paragraphStyle: paragraph]
        }
        let muted = attrs(.honey(Honey.gutter)), current = attrs(.honey(Honey.fg))
        let fresh = attrs(NSColor.honey(Honey.gutter).withAlphaComponent(0.7))
        let lineHeight = ceil(font.ascender - font.descender)
        textView.forEachVisibleLine(lineIndex: lineIndex) { line, top, height, baseline in
            guard let commit = blame.commit(forLine: line) else { return }
            let y = top + baseline - font.ascender
            guard y + lineHeight >= dirtyRect.minY, y <= dirtyRect.maxY else { return }
            if line == hoveredLine || line == cardLine {
                NSColor.honey(Honey.surface2).setFill()
                NSBezierPath(roundedRect: NSRect(x: 4, y: top, width: bounds.width - 9, height: height), xRadius: 4, yRadius: 4).fill()
            }
            let style = line == currentLine ? current : commit.isUncommitted ? fresh : muted
            (commit.label as NSString).draw(with: NSRect(x: 10, y: y, width: bounds.width - 20, height: lineHeight),
                                            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: style)
        }
    }

    /// Where `line` shows in this view, if it does.
    func rect(ofLine target: Int) -> NSRect? {
        var found: NSRect?
        textView?.forEachVisibleLine(lineIndex: lineIndex) { line, top, height, _ in
            if line == target { found = NSRect(x: 0, y: top, width: bounds.width, height: height) }
        }
        guard let found, found.intersects(bounds) else { return nil }
        return found
    }

    private func line(at point: NSPoint) -> Int? {
        guard let blame = usableBlame else { return nil }
        var found: Int?
        textView?.forEachVisibleLine(lineIndex: lineIndex) { line, top, height, _ in
            if point.y >= top, point.y < top + height, line < blame.lineCount { found = line }
        }
        return found
    }

    // MARK: The pointer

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
        pointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        pointer(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        pointerLeft()
    }

    func pointer(at point: NSPoint) {
        let line = bounds.contains(point) ? line(at: point) : nil
        guard line != hoveredLine else { return }
        hoveredLine = line
        onHover?(line)
    }

    /// The pointer left, or the text scrolled under it.
    func pointerLeft() {
        guard hoveredLine != nil || cardLine != nil else { return }
        hoveredLine = nil
        onHover?(nil)
    }

    // MARK: VoiceOver

    /// The caret's line's commit, for VoiceOver.
    private func updateAccessibilityValue() {
        let commit = usableBlame?.commit(forLine: currentLine)
        setAccessibilityValue(commit.map { BlameCardContent(commit: $0, message: nil).spoken } ?? "")
    }
}

// MARK: - The card

/// What the card shows of a line's commit.
struct BlameCardContent: Equatable {
    let commit: BlameCommit
    /// The whole message, once git has said it; the summary until then.
    var message: String?

    var date: String? {
        guard let date = commit.date else { return nil }
        let format = DateFormatter()
        format.dateStyle = .medium
        format.timeStyle = .short
        // The time as the author's clock said it.
        if let zone = commit.authorTimeZone { format.timeZone = zone }
        let ago = RelativeDateTimeFormatter()
        ago.unitsStyle = .full
        return "\(format.string(from: date)) · \(ago.localizedString(for: date, relativeTo: Date()))"
    }

    /// The message's paragraphs, each on one line: commit messages are
    /// broken at about 72 characters, which the card's width would break
    /// again in other places.
    var text: String {
        guard let message else { return commit.summary }
        return message.components(separatedBy: "\n\n")
            .map { $0.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }
            .joined(separator: "\n\n")
    }

    /// What VoiceOver says.
    var spoken: String {
        if commit.isUncommitted { return "\(BlameCommit.uncommittedLabel). \(Self.uncommittedNote)" }
        return [commit.author, commit.email, date, "Commit \(commit.shortHash)", text].compactMap(\.self)
            .filter { !$0.isEmpty }.joined(separator: ". ")
    }

    static let uncommittedNote = "This line has changed since the last commit."
}

/// The card beside a line of the blame column: who, when, which commit and
/// its message. It floats over the editor in a window of its own, takes no
/// clicks and goes with the pointer, a scroll, an edit or Escape.
final class BlameCard {
    private var panel: NSPanel?
    private let model = BlameCardModel()
    private(set) var content: BlameCardContent?
    private var anchor = NSRect.zero
    private var columnRight = 0.0
    /// Bumped by every opening: the steps of an earlier one stop.
    private var opening = 0
    /// Still widening: the height it grows to next is `targetHeight`.
    private var isOpening = false
    private var targetHeight = 0.0

    var isShown: Bool { panel?.isVisible == true }
    /// How much of the card shows, or is on its way to (for the self-test).
    var shownSize: NSSize { NSSize(width: model.width, height: model.height) }
    var fullSize: NSSize { NSSize(width: BlameCardDetails.width, height: model.fullHeight) }

    /// How fast it opens: sideways, then down.
    static var widen: Double { 0.16 * slowdown }
    static var lengthen: Double { 0.22 * slowdown }
    /// -KiriBlameCardSlow <factor>: the opening that many times slower,
    /// to see it step by step.
    private static var slowdown: Double {
        #if DEBUG || KIRI_SELFTEST
        max(UserDefaults.standard.double(forKey: "KiriBlameCardSlow"), 1)
        #else
        1
        #endif
    }

    /// Shows it beside `anchor` (a line of the column, on the screen), to
    /// the right of the column. A card that wasn't showing opens.
    func show(_ content: BlameCardContent, beside anchor: NSRect, columnRight: CGFloat, in window: NSWindow) {
        self.anchor = anchor
        self.columnRight = columnRight
        let wasShown = isShown
        let panel = self.panel ?? makePanel()
        if panel.parent !== window {
            panel.parent?.removeChildWindow(panel)
            window.addChildWindow(panel, ordered: .above)
        }
        panel.appearance = window.effectiveAppearance
        apply(content, opening: !wasShown)
        panel.orderFront(nil)
    }

    /// The whole message came: the card says it, if it still shows that commit.
    func update(_ content: BlameCardContent) {
        guard isShown, self.content?.commit.hash == content.commit.hash else { return }
        apply(content, opening: false)
    }

    private func apply(_ content: BlameCardContent, opening open: Bool) {
        guard let panel else { return }
        self.content = content
        let full = BlameCardDetails.size(content).height
        let header = BlameCardDetails.size(content, headerOnly: true).height
        // The window holds the whole card from the start; the card opens
        // inside it.
        model.content = content
        model.fullHeight = full
        let margin = BlameCardFrame.margin
        let size = NSSize(width: BlameCardDetails.width + 2 * margin, height: full + 2 * margin)
        let screen = (panel.parent?.screen ?? NSScreen.main)?.visibleFrame ?? .infinite
        // The card's top at the line's, right of the column.
        var origin = NSPoint(x: columnRight + 6 - margin, y: anchor.maxY + margin - size.height)
        // On the screen: up from the line when it would go off the bottom.
        if origin.y < screen.minY { origin.y = min(anchor.minY - margin, screen.maxY - size.height) }
        origin.x = min(origin.x, screen.maxX - size.width)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        targetHeight = full
        if open {
            self.open(header: header)
        } else if !isOpening {
            model.width = BlameCardDetails.width
            // (The message coming makes it longer: down, as it opened.)
            withAnimation(Self.motion.shape) { model.height = full }
        }
        #if DEBUG || KIRI_SELFTEST
        // -KiriBlameCardSnapshot <png>: the card drawn to a file, for when
        // the screen can't be captured.
        if let path = UserDefaults.standard.string(forKey: "KiriBlameCardSnapshot") {
            let renderer = ImageRenderer(content: BlameCardDetails(content: content).background(Color.honeySurface).padding(12)
                .environment(\.colorScheme, panel.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light))
            renderer.scale = 2
            if let image = renderer.cgImage {
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
                    .write(to: URL(fileURLWithPath: path))
            }
        }
        #endif
    }

    /// A box the header's height grows sideways from the avatar to the
    /// name and email, then down to the rest. All at once with Motion off,
    /// a fade with less motion.
    private func open(header: Double) {
        opening += 1
        let mine = opening
        let motion = Self.motion
        guard !motion.off, !motion.reduced else {
            model.width = BlameCardDetails.width
            model.height = targetHeight
            if !motion.off, let panel {
                panel.alphaValue = 0
                NSAnimationContext.runAnimationGroup { $0.duration = Honey.quick; panel.animator().alphaValue = 1 }
            }
            return
        }
        panel?.alphaValue = 1
        // The avatar's circle, with the card's padding round it.
        model.width = min(header, BlameCardDetails.width)
        model.height = header
        // (Drawn closed first: changed in the same turn, SwiftUI would
        // only see where it ends.)
        panel?.contentView?.layoutSubtreeIfNeeded()
        isOpening = true
        DispatchQueue.main.async { [weak self] in
            guard let self, self.opening == mine else { return }
            withAnimation(.easeOut(duration: Self.widen)) {
                self.model.width = BlameCardDetails.width
            } completion: { [weak self] in
                guard let self, self.opening == mine else { return }
                // Down to all of it: the whole message, if it came meanwhile.
                self.isOpening = false
                withAnimation(.spring(response: Self.lengthen * 1.6, dampingFraction: 0.86)) {
                    self.model.height = self.targetHeight
                }
            }
        }
    }

    /// Settings ▸ Motion and the system's Reduce Motion.
    private static var motion: HoneyMotion {
        let level = UserDefaults.standard.string(forKey: Prefs.motionKey).flatMap(HoneyMotionLevel.init(rawValue:)) ?? .system
        return HoneyMotion(HoneyAppearance(motion: level), systemReduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        opening += 1
        isOpening = false
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
        content = nil
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // (The card draws its own: the window's would be the shape it had
        // when it was made, not the one it grows into.)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.setAccessibilityElement(false)
        let host = NSHostingView(rootView: BlameCardFrame(model: model))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        return panel
    }
}

struct BlameCardDetails: View {
    let content: BlameCardContent
    /// Only the header: what shows first, as the card opens.
    var headerOnly = false
    private var commit: BlameCommit { content.commit }

    static let width = 340.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if commit.isUncommitted {
                Label(BlameCommit.uncommittedLabel, systemImage: "pencil.line")
                    .font(.honey(.subheadline, weight: .bold))
                    .foregroundStyle(Color.honeyFg)
                if !headerOnly {
                    Text(BlameCardContent.uncommittedNote)
                        .font(.honey(.footnote))
                        .foregroundStyle(Color.honeyMuted)
                }
            } else {
                HStack(alignment: .center, spacing: 10) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 24))
                        .foregroundStyle(Color.honeyAccentInk)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(commit.author.isEmpty ? commit.email : commit.author)
                            .font(.honey(.subheadline, weight: .bold))
                            .foregroundStyle(Color.honeyFg)
                        if !commit.email.isEmpty, !commit.author.isEmpty {
                            Text(commit.email).font(.honey(.footnote)).foregroundStyle(Color.honeyMuted)
                        }
                    }
                    .lineLimit(1)
                }
                if !headerOnly {
                    VStack(alignment: .leading, spacing: 4) {
                        if let date = content.date {
                            Label(date, systemImage: "calendar")
                        }
                        Label(commit.hash, systemImage: "number")
                            .font(.honeyMono(size: 10.5))
                    }
                    .font(.honey(.footnote))
                    .foregroundStyle(Color.honeyMuted)
                    .labelStyle(BlameLabelStyle())
                    if !content.text.isEmpty {
                        Rectangle().fill(Color.honeyLine).frame(height: 1)
                        Text(content.text)
                            .font(.honey(.callout))
                            .foregroundStyle(Color.honeyFg)
                            .lineLimit(14)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(14)
        .frame(width: Self.width, alignment: .leading)
    }

    /// Its size, as it would be laid out.
    static func size(_ content: BlameCardContent, headerOnly: Bool = false) -> NSSize {
        NSHostingView(rootView: BlameCardDetails(content: content, headerOnly: headerOnly)).fittingSize
    }
}

/// How much of the card shows: it opens as a box of the header's height,
/// growing sideways from the avatar to the name and email, then down to
/// the rest (`BlameCard.open`).
@Observable final class BlameCardModel {
    var content = BlameCardContent(commit: .uncommitted)
    var width = BlameCardDetails.width
    var height = 0.0
    /// The details' whole height, which the window is made to hold.
    var fullHeight = 0.0
}

/// The card: the part of `BlameCardDetails` the model shows, on the card's
/// surface, with its shadow, in a window a margin bigger all round.
struct BlameCardFrame: View {
    let model: BlameCardModel

    /// Room around the card in its window for the shadow.
    static let margin = 16.0

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Honey.Radius.card.value, style: .continuous)
        BlameCardDetails(content: model.content)
            .frame(width: model.width, height: model.height, alignment: .topLeading)
            .clipShape(shape)
            .background(Color.honeySurface, in: shape)
            .overlay(shape.strokeBorder(Color.honeyLine))
            .compositingGroup()
            .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
            .padding(Self.margin)
            .frame(width: BlameCardDetails.width + 2 * Self.margin, height: model.fullHeight + 2 * Self.margin,
                   alignment: .topLeading)
    }
}

private struct BlameLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.imageScale(.small)
            configuration.title
        }
    }
}
