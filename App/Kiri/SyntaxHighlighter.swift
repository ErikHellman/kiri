import AppKit
import KiriKit
import KiriSyntax

/// Colors the editor's text. Tree-sitter parses on a background queue
/// (incrementally, after each burst of edits). The visible part of the
/// text, plus a margin, is colored at once. The rest gets its colors in
/// pieces while nothing happens (`fill`): colors set on text that scrolls
/// into view make TextKit 2 lay it out again, which moves what is on the
/// screen. Languages without a grammar use the fallback lexer.
final class SyntaxHighlighter {
    private weak var textView: NSTextView?
    private(set) var language = Language.plainText
    private var parser: SyntaxParser?
    private let queue = DispatchQueue(label: "se.hellsoft.kiri.syntax", qos: .userInitiated)
    /// The latest parse, and the edit count it matches.
    private var snapshot: SyntaxSnapshot?
    private var snapshotVersion = -1
    /// Edits since the last parse started.
    private var pendingEdits: [SyntaxEdit] = []
    private var version = 0
    private var parsing = false
    /// Parts of the text colored from the current snapshot.
    private var colored = IndexSet()
    private var scheduled = false
    /// Parts of the text that have their colors, wherever they are: what the
    /// visible part doesn't have to change when it gets there.
    private var filled = IndexSet()
    var baseFont: NSFont = .monospacedSystemFont(ofSize: 13, weight: .regular) { didSet { fonts = [:] } }
    /// Headings and strong text (`EditorFont`, in the editor's family).
    var boldFont: NSFont = .monospacedSystemFont(ofSize: 13, weight: .bold) { didSet { fonts = [:] } }
    /// The text is prose: its fonts have the letters of `EditorFont.withSystemLetters`.
    /// (Set before `baseFont`, which has them already.)
    var systemLetters = false
    /// Whether the `#` headings of Markdown may be larger than the text: the
    /// setting, and how the text is laid out.
    var mayEnlargeHeadings: () -> Bool = { true }
    /// What the colors in the text were made with.
    private var enlarged = false

    /// Files bigger than this skip Tree-sitter and use the fallback lexer.
    nonisolated static let treeSitterLimit = 10 * 1024 * 1024
    /// Extra text colored above and below the viewport, in UTF-16 units.
    static let margin = 4000
    /// Longer texts (UTF-16 units) are colored only where they are visible.
    /// (At this size the rest takes about a second, and each stretch of color
    /// in the storage makes an edit a little slower.)
    static let fillLimit = 1024 * 1024

    init(textView: NSTextView) {
        self.textView = textView
    }

    var length: Int { textView?.textStorage?.length ?? 0 }

    func setLanguage(_ language: Language, force: Bool = false) {
        guard force || language != configured else { return }
        configured = language
        self.language = language
        parser = nil
        snapshot = nil
        pendingEdits = []
        version += 1
        editsInParse = []
        lastActivity = .now
        clearColors()
        loadingGrammar = false
        waiting = []
        guard length <= Self.treeSitterLimit, SyntaxGrammar.supportedIDs.contains(language.id) else {
            setNeedsHighlight()
            return
        }
        // Load the grammar (compiling its query takes a moment) off the main
        // thread, then parse from scratch there too.
        loadingGrammar = true
        let generation = version
        let id = language.id
        queue.async { [weak self] in
            let parser = SyntaxGrammar.forLanguage(id: id).flatMap(SyntaxParser.init(grammar:))
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.language.id == id, self.loadingGrammar else { return }
                    _ = generation
                    self.loadingGrammar = false
                    self.parser = parser
                    self.pendingEdits = []
                    self.startParseIfNeeded(force: true)
                    self.setNeedsHighlight()
                    self.parseEnded()
                }
            }
        }
    }

    /// The language last set up (updateNSView calls setLanguage often).
    private var configured: Language?

    /// While a grammar loads, nothing is colored (instead of the fallback
    /// lexer flashing first).
    private var loadingGrammar = false

    /// The whole text was replaced (a document load).
    func textReplaced() {
        setLanguage(language, force: true)
    }

    /// Call from the text storage delegate for every character edit: `old`
    /// (UTF-16 range) was replaced by `newLength` units.
    func didEdit(_ edit: SyntaxEdit, old: Range<Int>, newLength: Int) {
        version += 1
        if parser != nil {
            pendingEdits.append(edit)
            if parsing { editsInParse.append((old, newLength)) }
        }
        colored = IndexSet()
        filled.follow(old: old, newLength: newLength)
        lastActivity = .now
        startParseIfNeeded()
        setNeedsHighlight()
    }

    /// The viewport moved, or the text view got another size: new colors can
    /// do that too, so it alone is no activity.
    func visibleRangeChanged() {
        let place = textView?.enclosingScrollView?.contentView.bounds.origin
        if place != lastPlace { lastActivity = .now }
        lastPlace = place
        setNeedsHighlight()
    }

    /// The fonts changed.
    func invalidateColors() {
        colored = IndexSet()
        filled = IndexSet()
        looks += 1
        lastActivity = .now
        setNeedsHighlight()
    }

    // MARK: Parsing

    /// The parse of the text as it is now. Nil while a parse runs, without a
    /// grammar, and after a parse that failed.
    var currentSnapshot: SyntaxSnapshot? { snapshotVersion == version ? snapshot : nil }

    /// A parse of the text as it is now is on its way.
    var isParsing: Bool {
        loadingGrammar || parser != nil && snapshotVersion != version && (parsing || !pendingEdits.isEmpty)
    }

    /// Who waits for the parse that is on its way.
    private var waiting: [() -> Void] = []

    /// Calls `done` one time on the main thread, when no parse is on its way
    /// any more. (Not after a change of the language: that text is another one.)
    func whenParsed(_ done: @escaping () -> Void) { waiting.append(done) }

    private func parseEnded() {
        guard !isParsing, !waiting.isEmpty else { return }
        let done = waiting
        waiting = []
        for call in done { call() }
    }

    private func startParseIfNeeded(force: Bool = false) {
        guard let parser, !parsing, force || !pendingEdits.isEmpty, let storage = textView?.textStorage else { return }
        // Parse an immutable copy; later edits queue up for the next round.
        // swiftlint:disable:next force_cast - an NSString's copy is one
        let text = storage.string.copy() as! NSString
        let edits = pendingEdits
        pendingEdits = []
        let parseVersion = version
        parsing = true
        editsInParse = []
        nonisolated(unsafe) let unsafeText = text
        queue.async { [weak self] in
            let snap = parser.parse(unsafeText, edits: edits)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.parsing = false
                    // The parser was replaced (new language, Revert) while this ran:
                    // drop the result and start the new parser's first parse.
                    guard self.parser === parser else {
                        if self.parser != nil, self.snapshot == nil { self.startParseIfNeeded(force: true) }
                        return
                    }
                    if let snap {
                        self.snapshot = snap
                        self.snapshotVersion = parseVersion
                        self.colored = IndexSet()
                        self.filled.subtract(self.changed(by: snap))
                    }
                    if !self.pendingEdits.isEmpty { self.startParseIfNeeded() }
                    self.setNeedsHighlight()
                    self.parseEnded()
                }
            }
        }
    }

    // MARK: Coloring

    /// What `mayEnlargeHeadings` says can have changed.
    func headingsChanged() { setNeedsHighlight() }

    private func setNeedsHighlight() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                self?.scheduled = false
                self?.highlightVisible()
            }
        }
    }

    private func visibleRange() -> Range<Int>? {
        guard let tv = textView, let tlm = tv.textLayoutManager, let storage = tv.textStorage else { return nil }
        let len = storage.length
        guard len > 0 else { return nil }
        var lower = 0, upper = len
        if let viewport = tlm.textViewportLayoutController.viewportRange {
            lower = tlm.offset(from: tlm.documentRange.location, to: viewport.location)
            upper = tlm.offset(from: tlm.documentRange.location, to: viewport.endLocation)
        } else {
            upper = min(len, 20_000)
        }
        // (The viewport can still be the one of a longer text: when the
        // text gets much shorter, it follows only at the next layout.)
        lower = min(max(0, lower), len)
        upper = min(max(lower, upper), len)
        return max(0, lower - Self.margin)..<min(len, upper + Self.margin)
    }

    /// The parts of a range that show: folded lines don't, and there can be
    /// very many of them between two lines on the screen.
    var visibleParts: (Range<Int>) -> [Range<Int>] = { [$0] }

    /// The headings are larger now. (Not in a text that is colored only
    /// where it shows: it would move with each new part.)
    private var enlargesHeadings: Bool {
        language == .markdown && parser != nil && length <= Self.fillLimit && mayEnlargeHeadings()
    }

    private func highlightVisible() {
        defer { setNeedsFill() }
        if enlarged != enlargesHeadings {
            enlarged.toggle()
            // (All of it: a text that got too long keeps no large heading
            // out of sight.)
            if !enlarged { clearColors() }
            colored = IndexSet()
            filled = IndexSet()
            looks += 1
        }
        guard language != .plainText, !loadingGrammar, let range = visibleRange() else { return }
        for part in visibleParts(range) {
            let needed = IndexSet(integersIn: part).subtracting(colored)
            guard let first = needed.first, let last = needed.last else { continue }
            highlight(first..<(last + 1))
        }
    }

    private func highlight(_ target: Range<Int>) {
        let spans: [SyntaxSpan]
        var headings: [HeadingSpan] = []
        if parser != nil {
            // Only color from a parse that matches the text exactly.
            guard let snapshot, snapshotVersion == version else { return }
            (spans, headings) = snapshot.look(in: target)
            if !enlarged { headings = [] }
        } else {
            guard let text = textView?.string else { return }
            spans = FallbackHighlighter.spans(in: text, language: language, range: target)
        }
        apply(SyntaxRun.runs(of: spans, headings: headings, in: target), in: target, crossfades: true)
        colored.insert(integersIn: target)
        filled.insert(integersIn: target)
        #if DEBUG || KIRI_SELFTEST
        Self.onColored?(version)
        #endif
    }

    // MARK: The rest of the text

    /// One at a time and out of the way of the parses, which typing waits for.
    private let fillQueue = DispatchQueue(label: "se.hellsoft.kiri.syntax.fill", qos: .utility)
    /// The last edit, scroll or change of the language or the fonts.
    private var lastActivity = ContinuousClock.now
    /// Where the text was scrolled to.
    private var lastPlace: NSPoint?
    /// Counts what makes colors found before it wrong, besides edits.
    private var looks = 0
    private var fillScheduled = false
    /// The edits since the parse that is running began.
    private var editsInParse: [(old: Range<Int>, newLength: Int)] = []

    /// The text is left alone for this long before the rest is colored.
    private static let fillPause = Duration.milliseconds(250)
    /// A piece of the rest (UTF-16 units): what the spans are found for at
    /// once, about 10 ms of work.
    private static let fillPiece = 16 * 1024

    #if DEBUG || KIRI_SELFTEST
    /// How often the rest had to wait again because the text wasn't at rest.
    private(set) var fillPauses = 0
    #endif

    /// Whether all of the text has its colors, or never will.
    var isFilled: Bool { missing == nil }

    /// What still has no colors, in one piece, the nearest to the viewport first.
    private var missing: Range<Int>? {
        let length = length
        guard language != .plainText, length > 0, length <= Self.fillLimit else { return nil }
        let rest = IndexSet(integersIn: 0..<length).subtracting(filled)
        guard let first = rest.first else { return nil }
        let middle = visibleRange().map { ($0.lowerBound + $0.upperBound) / 2 } ?? 0
        let above = rest.integerLessThan(middle), below = rest.integerGreaterThanOrEqualTo(middle)
        if let below, above.map({ below - middle <= middle - $0 }) ?? true {
            let end = rest.rangeView(of: below..<length).first?.upperBound ?? length
            return below..<min(end, below + Self.fillPiece)
        }
        let last = above ?? first
        let start = rest.rangeView(of: 0..<last + 1).last?.lowerBound ?? 0
        return max(start, last + 1 - Self.fillPiece)..<last + 1
    }

    /// Where `snapshot` differs from the parse before it, in the text as it is now.
    private func changed(by snapshot: SyntaxSnapshot) -> IndexSet {
        guard let changes = snapshot.changes else { return IndexSet(integersIn: 0..<max(length, 1)) }
        var set = IndexSet()
        for range in changes { set.insert(integersIn: range) }
        for edit in editsInParse { set.follow(old: edit.old, newLength: edit.newLength) }
        return set
    }

    private func setNeedsFill() {
        guard !fillScheduled, missing != nil else { return }
        fillScheduled = true
        // (Text that is being composed can stay so for long.)
        let rest = textView?.hasMarkedText() == true ? Self.fillPause : Self.fillPause - (ContinuousClock.now - lastActivity)
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.001, rest / .seconds(1))) { [weak self] in
            MainActor.assumeIsolated {
                self?.fillScheduled = false
                self?.fill()
            }
        }
    }

    /// Finds the colors of the next piece in the background and gives them
    /// to the text, if it is still the same and still at rest by then.
    private func fill() {
        guard !loadingGrammar, let textView, let range = missing else { return }
        guard isAtRest else {
            #if DEBUG || KIRI_SELFTEST
            fillPauses += 1
            #endif
            return setNeedsFill()
        }
        let find: () -> (spans: [SyntaxSpan], headings: [HeadingSpan])
        if parser != nil {
            // (The next parse asks for it again.)
            guard snapshotVersion == version, let snapshot = snapshot?.copy() else { return }
            find = { snapshot.look(in: range) }
        } else {
            let text = textView.string, language = language
            find = { (FallbackHighlighter.spans(in: text, language: language, range: range), []) }
        }
        fillScheduled = true
        let version = version, looks = looks, enlarged = enlarged
        nonisolated(unsafe) let work = find
        fillQueue.async { [weak self] in
            let found = work()
            let runs = SyntaxRun.runs(of: found.spans, headings: enlarged ? found.headings : [], in: range)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.fillScheduled = false
                    if self.version == version, self.looks == looks, self.isAtRest {
                        self.apply(runs, in: range, crossfades: false)
                        self.colored.insert(integersIn: range)
                        self.filled.insert(integersIn: range)
                    }
                    self.setNeedsFill()
                }
            }
        }
    }

    /// No edit, no scroll and no text that is still being composed.
    private var isAtRest: Bool {
        ContinuousClock.now - lastActivity >= Self.fillPause && textView?.hasMarkedText() == false
    }

    /// Crossfade recolors (typing animations on) instead of snapping.
    var crossfade = false
    /// The latest edit, whose own characters may change color without a crossfade.
    var lastEdit: NSRange?

    /// Gives the text in `range` the looks of `runs`, and changes only what
    /// looks different: TextKit lays out again whatever is changed.
    private func apply(_ runs: [SyntaxRun], in range: Range<Int>, crossfades: Bool) {
        guard let storage = textView?.textStorage, range.upperBound <= storage.length else { return }
        var changes: [(range: NSRange, color: NSColor?, font: NSFont?)] = []
        var recolors = false, resizes = false
        for run in runs {
            let color = run.color.map(Self.color) ?? Self.fgColor
            let font = font(face: run.face, level: run.level)
            storage.enumerateAttributes(in: NSRange(location: run.range.lowerBound, length: run.range.count),
                                        options: .longestEffectiveRangeNotRequired) { old, part, _ in
                let newColor = old[.foregroundColor] as? NSColor === color ? nil : color
                // (Where the font has no such character, the storage puts
                // another one there and keeps ours beside it.)
                let oldFont = (old[Self.originalFont] ?? old[.font]) as? NSFont
                let newFont = oldFont == font ? nil : font
                if newFont != nil, oldFont?.pointSize != font.pointSize { resizes = true }
                guard newColor != nil || newFont != nil else { return }
                changes.append((part, newColor, newFont))
                if crossfades, crossfade, !recolors, newColor != nil { recolors = isSeen(part, in: storage.mutableString) }
            }
        }
        guard !changes.isEmpty else { return }
        if recolors, let layer = textView?.layer {
            // Fade the text view from its current picture to the new colors.
            let t = CATransition()
            t.type = .fade
            t.duration = 0.12
            layer.add(t, forKey: "recolor")
        }
        let change = {
            storage.beginEditing()
            for change in changes {
                if let color = change.color { storage.addAttribute(.foregroundColor, value: color, range: change.range) }
                if let font = change.font { storage.addAttribute(.font, value: font, range: change.range) }
            }
            storage.endEditing()
        }
        if resizes { keepingTop(change) } else { change() }
    }

    /// Changes the size of some text, while the line at the top of the
    /// screen stays where it is.
    private func keepingTop(_ change: () -> Void) {
        guard let textView, let clip = textView.enclosingScrollView?.contentView, let tlm = textView.textLayoutManager,
              clip.bounds.minY > textView.textContainerOrigin.y,
              let first = tlm.textLayoutFragment(for: CGPoint(x: 0, y: clip.bounds.minY - textView.textContainerOrigin.y))
        else { return change() }
        let location = first.rangeInElement.location
        /// (On the screen: a text of another height can also get another
        /// origin, and be scrolled.)
        func place(of fragment: NSTextLayoutFragment) -> CGFloat {
            fragment.layoutFragmentFrame.minY + textView.textContainerOrigin.y - clip.bounds.minY
        }
        let before = place(of: first)
        change()
        tlm.textViewportLayoutController.layoutViewport()
        guard let after = tlm.textLayoutFragment(for: location).map(place), abs(after - before) >= 0.01 else { return }
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + after - before))
        textView.enclosingScrollView?.reflectScrolledClipView(clip)
        // (Not the person's.)
        lastPlace = clip.bounds.origin
    }

    /// The size of what was just typed, until the text is parsed again: in a
    /// heading as large as the heading, on a line after it like other text.
    /// (AppKit gives it the look of the character before it.)
    func typed(in range: NSRange, of storage: NSTextStorage) {
        guard enlarged, range.length > 0, range.length <= Self.margin else { return }
        let text = storage.mutableString, end = NSMaxRange(range)
        func font(at place: Int) -> NSFont? {
            (storage.attribute(Self.originalFont, at: place, effectiveRange: nil)
                ?? storage.attribute(.font, at: place, effectiveRange: nil)) as? NSFont
        }
        var start = range.location
        while start < end {
            var lineStart = 0, lineEnd = 0, contentsEnd = 0
            text.getLineStart(&lineStart, end: &lineEnd, contentsEnd: &contentsEnd, for: NSRange(location: start, length: 0))
            // (A line feed after a carriage return is past the contents.)
            let new = start..<max(start, min(end, contentsEnd))
            var size: CGFloat?
            if !new.isEmpty, Self.startsHeading(text, from: lineStart, to: contentsEnd) {
                // (Several carets can type into it at once: any letter that
                // is large already says so. In a code block, none is.)
                size = (lineStart..<contentsEnd).lazy.compactMap { font(at: $0)?.pointSize }.first { $0 > self.baseFont.pointSize }
            }
            for i in new.lowerBound..<min(end, lineEnd) {
                guard let old = font(at: i) else { continue }
                let wanted = (i < contentsEnd ? size : nil) ?? baseFont.pointSize
                if old.pointSize != wanted {
                    storage.addAttribute(.font, value: EditorFont.resized(old, to: wanted), range: NSRange(location: i, length: 1))
                }
            }
            start = max(lineEnd, start + 1)
        }
    }

    /// Whether a line reads like a `#` heading, also one in a list or a quote.
    private static func startsHeading(_ text: NSString, from start: Int, to end: Int) -> Bool {
        var i = start
        while i < end, let c = Unicode.Scalar(text.character(at: i)), " \t>-*+.)0123456789".unicodeScalars.contains(c) { i += 1 }
        var marks = 0
        while i < end, text.character(at: i) == 0x23 { i += 1; marks += 1 }
        return 1...3 ~= marks && (i == end || text.character(at: i) == 0x20 || text.character(at: i) == 0x09)
    }

    static let originalFont = NSAttributedString.Key("NSOriginalFont")

    /// Whether a new color shows in `range`: some of it is outside the latest
    /// edit and not white space.
    private func isSeen(_ range: NSRange, in text: NSString) -> Bool {
        let skip = lastEdit.map { max(0, $0.location - 1)..<(NSMaxRange($0) + 1) } ?? 0..<0
        return (range.location..<NSMaxRange(range)).contains { i in
            guard !skip.contains(i) else { return false }
            let c = text.character(at: i)
            return c != 0x20 && c != 0x0A && c != 0x09
        }
    }

    private func clearColors() {
        guard let storage = textView?.textStorage, storage.length > 0 else { return }
        let all = NSRange(location: 0, length: storage.length)
        keepingTop {
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: Self.fgColor, range: all)
            storage.addAttribute(.font, value: baseFont, range: all)
            storage.endEditing()
        }
        colored = IndexSet()
        filled = IndexSet()
    }

    #if DEBUG || KIRI_SELFTEST
    /// Self-test hook: called after the visible range is colored.
    static var onColored: ((Int) -> Void)?
    #endif

    private static var colors: [SyntaxKind: NSColor] = [:]
    static let fgColor = NSColor.honey(Honey.fg)

    static func color(_ kind: SyntaxKind) -> NSColor {
        if let c = colors[kind] { return c }
        let c = NSColor.honey(kind.token)
        colors[kind] = c
        return c
    }

    private struct Look: Hashable {
        let face: SyntaxKind?
        let level: Int
    }
    private var fonts: [Look: NSFont] = [:]

    private func font(face: SyntaxKind?, level: Int) -> NSFont {
        let look = Look(face: face, level: level)
        if let font = fonts[look] { return font }
        var font = switch face {
        case nil: baseFont
        case .emphasis: NSFontManager.shared.convert(baseFont, toHaveTrait: .italicFontMask)
        default: boldFont
        }
        if level > 0 { font = font.withSize(baseFont.pointSize * SyntaxRun.scale(ofLevel: level)) }
        if systemLetters { font = EditorFont.withSystemLetters(font) }
        fonts[look] = font
        return font
    }
}
