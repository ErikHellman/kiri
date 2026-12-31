import AppKit
import KiriKit
import Observation

/// Edit ▸ Ask AI… (⌥⌘K) in one editor: the prompt, a request on its way, and
/// the review of what came back. The document changes only with Accept, as
/// one step of undo.
///
/// It acts on the selection, or without one on the whole document. The model
/// only writes text: Kiri decides where it goes, and the review shows what
/// that does to the document, never what the model says of it.
@Observable final class AIAssistant {
    enum Phase: Equatable {
        case closed
        /// The first use (`AINotice`).
        case notice(AINotice)
        case prompt, working, review
    }

    /// Where the prompt goes: under the selection's last line, in the
    /// editor's coordinates. Nil: at the top of the panel.
    struct Anchor: Equatable {
        var left: Double
        var bottom: Double
    }

    nonisolated static let title = "Ask AI…"
    static let actionName = "Ask AI"

    @ObservationIgnored weak var model: EditorModel?
    private(set) var phase = Phase.closed
    var instruction = ""
    /// Why there is no review, in the prompt until the next request.
    private(set) var problem: AIProblem?
    /// How many lines are selected; nil without a selection.
    private(set) var selectedLines: Int?
    private(set) var anchor: Anchor?
    private(set) var progress = AIProgress()
    private(set) var review: AIReview?
    /// Where an answer about the whole document goes; nil for a selection.
    private(set) var placement: AIPlacement?
    /// Bumped to put the keyboard in the prompt.
    private(set) var focusRequest = 0

    /// What was asked, and about which part of the text (UTF-16).
    @ObservationIgnored private var asked: (request: AIRequest, range: Range<Int>, caret: Int, document: String)?
    @ObservationIgnored private var answer = ""
    @ObservationIgnored private var edit: TextEdit?
    @ObservationIgnored private var work: Task<Void, Never>?
    @ObservationIgnored private var limit: Task<Void, Never>?
    @ObservationIgnored private var askedMode = AIMode.off
    /// The files that the review is about, when the model proposed changes itself.
    private(set) var batch: AIBatch?

    deinit {
        work?.cancel()
        limit?.cancel()
    }

    var isOpen: Bool { phase != .closed }
    var notice: AINotice? { if case .notice(let notice) = phase { notice } else { nil } }
    /// The prompt or the review shows (the notice has a place of its own).
    var showsCard: Bool { isOpen && notice == nil }

    private var controller: EditorController? { model?.controller }

    /// The text can be changed, by Kiri and with the person's own rights.
    static func canAsk(_ document: KiriDocument?) -> Bool {
        guard let document, document.holdsText, !document.isReadOnly else { return false }
        return document.remote.map { !$0.isElevated && !$0.needsSudoToRead } ?? true
    }

    /// Who gets the text, for the prompt.
    var modelName: String {
        AISettings.shared.mode == .server ? AISettings.shared.server?.name ?? "No server yet" : "Apple’s model, on this Mac"
    }

    /// The folder whose files the model can read, for the prompt.
    var folderName: String? { AISettings.shared.mode == .server ? AIFolder.root(for: controller?.tab)?.lastPathComponent : nil }

    // MARK: Opening and closing

    func open() {
        guard let model, let controller, let textView = controller.textView, textView.isEditable, !textView.hasMarkedText(),
              Self.canAsk(controller.document), controller.tab?.showsTextPreview != true, AISettings.shared.showsCommand else {
            NSSound.beep()
            return
        }
        model.find.close(focusEditor: false)
        model.goToLine.cancel(focusEditor: false)
        model.palette.close(focusEditor: false)
        textView.carets.collapse()
        guard phase != .working, phase != .review else { return }
        let mode = AISettings.shared.mode
        if mode == nil, let notice = AINotice.due(mode: mode, apple: AppleModelPlugin.state) {
            phase = .notice(notice)
            announce(notice.title + ". " + notice.text)
            return
        }
        problem = nil
        phase = .prompt
        aim()
        if let range = selection { textView.scrollRangeToVisible(NSRange(range)) }
        focusRequest += 1
        model.overlayChanged()
    }

    /// Escape: a running request stops and its prompt stays, the notice is
    /// answered with no, and the rest closes.
    func escape() {
        switch phase {
        case .closed: break
        case .notice: declineNotice()
        case .prompt: close()
        case .working: stop()
        case .review: discard()
        }
    }

    func close(focusEditor: Bool = true) {
        guard isOpen else { return }
        end()
        phase = .closed
        problem = nil
        anchor = nil
        model?.overlayChanged()
        if focusEditor { controller?.focus() }
    }

    private func end() {
        work?.cancel()
        limit?.cancel()
        work = nil
        limit = nil
        asked = nil
        review = nil
        edit = nil
        placement = nil
        batch = nil
        answer = ""
        progress = AIProgress()
    }

    // MARK: The notice

    func acceptNotice(openSettings: () -> Void) {
        switch notice {
        case .turnOnApple:
            AISettings.shared.choose(.apple)
            phase = .closed
            open()
        case .openSettings:
            close()
            openSettings()
        case nil: break
        }
    }

    /// Not now: no more of it, until the person turns it on in Settings.
    func declineNotice() {
        guard notice != nil else { return }
        AISettings.shared.choose(.off)
        close()
    }

    // MARK: What it is about

    private var selection: Range<Int>? {
        guard let range = controller?.textView?.selectedRange(), range.length > 0, range.location != NSNotFound else { return nil }
        return range.location..<NSMaxRange(range)
    }

    /// The prompt is about what is selected now.
    private func aim() {
        if let range = selection, let lines = controller?.currentLineIndex {
            selectedLines = lines.line(at: max(range.upperBound - 1, range.lowerBound)) - lines.line(at: range.lowerBound) + 1
        } else {
            selectedLines = nil
        }
        place()
    }

    /// The selection changed.
    func selectionChanged() { if phase == .prompt { aim() } }

    /// The text scrolled, or was laid out again.
    func layoutChanged() { if showsCard { place() } }

    private func place() {
        let new = spot
        if new != anchor { anchor = new }
    }

    private var spot: Anchor? {
        guard let range = asked.map({ $0.request.isWholeDocument ? nil : $0.range }) ?? selection, let controller,
              let container = controller.container, let textView = controller.textView else { return nil }
        let clip = container.scrollView.contentView.bounds, left = container.scrollView.frame.minX
        let last = max(range.upperBound - 1, range.lowerBound)
        // (Far from the viewport it isn't measured, which would move the text.)
        if let visible = textView.visibleCharacters(), !visible.range.isEmpty {
            if last < visible.range.lowerBound - Self.reach { return Anchor(left: left, bottom: 0) }
            if last > visible.range.upperBound + Self.reach { return Anchor(left: left, bottom: container.bounds.height) }
        }
        guard let bottom = controller.lineBottom(at: last) else { return nil }
        return Anchor(left: left, bottom: bottom - clip.minY + container.scrollView.frame.minY)
    }

    private static let reach = 2000

    // MARK: Asking

    func send() {
        guard phase == .prompt, let controller, let document = controller.document, let textView = controller.textView,
              Self.canAsk(document) else { return }
        guard instruction.contains(where: { !$0.isWhitespace }) else { return }
        let text = document.text, caret = textView.selectedRange().location
        let range = selection ?? 0..<text.utf16.count
        let request = AIRequest(instruction: instruction, text: (text as NSString).substring(with: NSRange(range)),
                                isWholeDocument: selection == nil)
        end()
        asked = (request, range, caret, text)
        askedMode = AISettings.shared.mode ?? .off
        problem = nil
        phase = .working
        let seconds = askedMode == .apple ? AIRequest.appleTimeLimit : AIRequest.timeLimit
        limit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            if !Task.isCancelled { self?.fail(.tookTooLong) }
        }
        let mode = askedMode, tab = controller.tab
        work = Task { [weak self] in
            do {
                var folder: AIFolder?
                if mode == .server, let tab, let root = AIFolder.root(for: tab) { folder = await AIFolder.make(root, for: tab) }
                let outcome = try await Self.ask(request, mode: mode, in: folder) { progress in
                    guard let self, self.phase == .working, self.asked?.request == request else { return }
                    self.progress = progress
                }
                guard !Task.isCancelled else { return }
                switch outcome {
                case .text(let answer): await self?.received(answer)
                case .changes(let changes): if let folder { self?.received(changes, in: folder) }
                }
            } catch {
                guard !Task.isCancelled else { return }
                self?.fail(error as? AIProblem ?? .other(error.localizedDescription))
            }
        }
    }

    private static func ask(_ request: AIRequest, mode: AIMode, in folder: AIFolder?,
                            progress: @escaping @MainActor @Sendable (AIProgress) -> Void) async throws -> AIOutcome {
        #if DEBUG || KIRI_SELFTEST
        if let modelForTests, mode == .apple { return .text(try await modelForTests(request, progress)) }
        #endif
        if mode == .apple { return .text(try await AppleModelPlugin.ask(request, progress: progress)) }
        let settings = AISettings.shared
        guard mode == .server, let server = settings.server, !settings.model.isEmpty else { throw AIProblem.noServer }
        let model = settings.model
        let client = AIServerClient(address: server, key: await AIKeychain.key(for: server))
        if let folder { return try await client.ask(request, in: folder, model: model, progress: progress) }
        return .text(try await client.ask(request, model: model, progress: progress))
    }

    #if DEBUG || KIRI_SELFTEST
    /// What answers for Apple's model in a test.
    static var modelForTests: ((AIRequest, @escaping @MainActor @Sendable (AIProgress) -> Void) async throws -> String)?
    /// What was counted, in order.
    static var countedForTests: [String] = []
    #endif

    private func received(_ raw: String) async {
        guard let asked else { return }
        guard let text = AIAnswer.text(raw, for: asked.request.text) else {
            fail(.empty)
            return
        }
        answer = text
        if asked.request.isWholeDocument {
            placement = .guess(answer: text, document: asked.document, instruction: asked.request.instruction, caret: asked.caret)
        }
        await lookAt()
    }

    // MARK: Several files

    /// The model proposed changes itself: the first of them is looked at.
    private func received(_ changes: [AIFileChange], in folder: AIFolder) {
        guard let asked, !changes.isEmpty else { return }
        look(at: AIBatch(changes, instruction: asked.request.instruction, folder: folder))
    }

    /// The review of `batch`'s file, in its own tab. This one's prompt goes.
    private func look(at batch: AIBatch) {
        guard !batch.isOfDocument else { return show(batch, mode: askedMode) }
        let mode = askedMode
        close(focusEditor: false)
        instruction = ""
        batch.open { [weak self] controller in
            if let ai = controller?.model.ai { ai.show(batch, mode: mode) } else { self?.lost(batch) }
        }
    }

    private func show(_ batch: AIBatch, mode: AIMode) {
        guard let document = controller?.document, Self.canAsk(document) else { return lost(batch) }
        limit?.cancel()
        problem = nil
        placement = nil
        askedMode = mode
        self.batch = batch
        instruction = batch.instruction
        phase = .working
        // (The file changed since the model read it.)
        guard document.text == batch.change.old else { return fail(.textChanged) }
        let old = batch.change.old
        answer = batch.change.new
        asked = (AIRequest(instruction: batch.instruction, text: old, isWholeDocument: true), 0..<old.utf16.count, 0, old)
        model?.overlayChanged()
        work = Task { [weak self] in await self?.lookAt() }
    }

    /// The file can't be opened any more.
    private func lost(_ batch: AIBatch) {
        instruction = batch.instruction
        phase = .working
        self.batch = batch
        fail(.other("“\(batch.change.path)” can’t be changed here."))
    }

    /// A review was answered: on to the next file, or the request is over.
    private func done(_ isAccepted: Bool, with batch: AIBatch?) {
        guard let batch else { return count(isAccepted ? "accepted" : "discarded") }
        batch.answered(isAccepted)
        if batch.next() { look(at: batch) } else { count(batch.accepted > 0 ? "accepted" : "discarded") }
    }

    /// No more of the files that are left. What was accepted stays.
    func discardAll() {
        guard phase == .review, let batch else { return }
        close()
        instruction = ""
        count(batch.accepted > 0 ? "accepted" : "discarded")
    }

    /// The review of the answer at its place.
    private func lookAt() async {
        guard let asked else { return }
        let isProse = model?.language == .markdown || model?.language == .plainText
        let place = placement
        let (edit, review) = await Self.review(answer, at: place, of: asked.range, caret: asked.caret, in: asked.document, isProse: isProse)
        guard !Task.isCancelled, self.asked != nil, placement == place else { return }
        guard !review.isEmpty else {
            fail(.unchanged)
            return
        }
        limit?.cancel()
        self.edit = edit
        self.review = review
        let isFirst = phase != .review
        phase = .review
        if isFirst { announce("Proposed change\(batch?.place.map { ", " + $0.lowercased() } ?? ""): \(review.summary). Return accepts it, Escape discards it.") }
    }

    @concurrent private nonisolated static func review(
        _ answer: String, at place: AIPlacement?, of range: Range<Int>, caret: Int, in document: String, isProse: Bool
    ) async -> (TextEdit, AIReview) {
        let edit = place?.edit(answer, in: document, caret: caret, isProse: isProse) ?? .replacing(range, with: answer, in: document)
        return (edit, AIReview(edit, in: document))
    }

    private func fail(_ problem: AIProblem) {
        guard phase == .working || phase == .review else { return }
        end()
        self.problem = problem
        phase = .prompt
        aim()
        focusRequest += 1
        count("failed")
        announce(problem.text)
    }

    /// Stop, or Escape while the model writes: back to the prompt.
    func stop() {
        guard phase == .working else { return }
        count("discarded")
        backToPrompt()
    }

    /// The person wants to say it another way.
    func askAgain() {
        guard phase == .review else { return }
        count(batch.map { $0.accepted > 0 } == true ? "accepted" : "discarded")
        backToPrompt()
    }

    private func backToPrompt() {
        end()
        phase = .prompt
        aim()
        focusRequest += 1
    }

    // MARK: The review

    /// The answer goes somewhere else in the document.
    func put(at place: AIPlacement) {
        guard phase == .review, placement != nil, place != placement else { return }
        placement = place
        work = Task { [weak self] in await self?.lookAt() }
    }

    func discard() {
        guard phase == .review else { return }
        let batch = batch
        close()
        done(false, with: batch)
    }

    func accept() {
        guard phase == .review, let edit, let asked, let controller, let textView = controller.textView, textView.isEditable,
              controller.document?.text == asked.document else {
            NSSound.beep()
            return
        }
        let batch = batch
        let isNew = placement != .document && batch == nil, length = answer.utf16.count, whole = asked.range
        // (Closed first: the edit would end the review.)
        close()
        instruction = ""
        // Carets are of the text that goes.
        textView.carets.leave()
        guard controller.replaceText(in: NSRange(edit.range), with: edit.text, actionName: Self.actionName) else {
            NSSound.beep()
            return
        }
        controller.endUndoStep()
        // The new text is selected, so that it can be asked about again.
        let new = !isNew ? NSRange(location: edit.range.lowerBound, length: 0)
            : asked.request.isWholeDocument ? NSRange(location: edit.range.lowerBound, length: edit.text.utf16.count)
            : NSRange(location: whole.lowerBound, length: length)
        textView.setSelectedRange(new)
        textView.scrollRangeToVisible(new)
        announce("The change is in the document.")
        done(true, with: batch)
    }

    /// The document was edited: a request, or an answer to it, was about
    /// another text.
    func edited() {
        switch phase {
        case .closed, .prompt: break
        case .notice:
            // (No answer: the next use asks again.)
            phase = .closed
        case .working, .review: fail(.textChanged)
        }
    }

    // MARK: Words

    /// The kind of model and how it ended, and nothing of what was asked.
    private func count(_ result: String) {
        Telemetry.track("ask_ai", ["mode": askedMode.rawValue, "result": result])
        #if DEBUG || KIRI_SELFTEST
        Self.countedForTests.append("\(askedMode.rawValue) \(result)")
        #endif
    }

    private func announce(_ text: String) {
        guard let textView = controller?.textView else { return }
        NSAccessibility.post(element: textView, notification: .announcementRequested,
                             userInfo: [.announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

extension AIReview {
    /// "2 lines removed, 3 added".
    var summary: String {
        func lines(_ n: Int) -> String { n == 1 ? "1 line" : "\(n) lines" }
        if removed == 0 { return "\(lines(added)) added" }
        if added == 0 { return "\(lines(removed)) removed" }
        return "\(lines(removed)) removed, \(added) added"
    }
}

extension EditorController {
    /// The bottom of the line on the screen that has the character at
    /// `offset` (UTF-16), in the text view.
    func lineBottom(at offset: Int) -> CGFloat? {
        guard let textView, let tlm = textView.textLayoutManager,
              let location = tlm.location(tlm.documentRange.location, offsetBy: offset) else { return nil }
        tlm.ensureLayout(for: NSTextRange(location: location))
        guard let fragment = tlm.textLayoutFragment(for: location) else { return nil }
        let inside = tlm.offset(from: fragment.rangeInElement.location, to: location)
        let line = fragment.textLineFragments.first { NSLocationInRange(inside, $0.characterRange) } ?? fragment.textLineFragments.last
        let frame = fragment.layoutFragmentFrame
        return textView.textContainerOrigin.y + frame.minY + (line?.typographicBounds.maxY ?? frame.height)
    }
}
