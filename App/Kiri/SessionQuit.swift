import AppKit
import KiriKit
import SwiftUI

/// Quitting with All tabs (`ReopenAtLaunch`): nothing is asked, and the next
/// launch brings back every tab with its unsaved text.
///
/// AppKit records its windows as the first thing it does in `terminate`,
/// with the recovery copy that each document has at that moment. So the
/// copies are written before: `prepare` asks what must be asked, writes the
/// copies that are missing or old, and only then does Kiri terminate. Both
/// ways to quit come through here: Kiri ▸ Quit, and the quit that macOS
/// sends as an Apple event (the Dock, logging out, an update).
///
/// A call of `terminate` that comes another way is caught when AppKit
/// reviews the documents (`review`). It has recorded its windows by then,
/// and `KeptCopies` brings the text back.
enum SessionQuit {
    /// Kiri is leaving with its session kept: AppKit hears that everything
    /// was reviewed, and what it closes stays as it is (`KiriDocument.close`),
    /// since closing a document deletes its recovery copy.
    private(set) static var keeping = false
    private static var current: Preparation?

    /// Kiri ▸ Quit.
    static func quit() {
        guard ReopenAtLaunch.keepsSession else { NSApp.terminate(nil); return }
        prepare { ready in
            guard ready else { return }
            leave()
            // (The windows take note of their copies first.)
            RunLoop.main.perform(inModes: [.common]) {
                MainActor.assumeIsolated {
                    // Something changed in this moment.
                    guard !documents.contains(where: { document in document.needsRecoveryCopy && !discarded.contains { $0 === document } }) else {
                        stay()
                        quit()
                        return
                    }
                    NSApp.terminate(nil)
                    // Still here: something else has stopped the quit.
                    stay()
                }
            }
        }
    }

    /// AppKit reviews the documents in `terminate`.
    static func review(then answer: @escaping (Bool) -> Void) {
        guard !keeping else { answer(true); return }
        prepare { ready in
            if ready { leave() }
            answer(ready)
        }
    }

    // MARK: Leaving

    private static var documents: [KiriDocument] { NSDocumentController.shared.documents.compactMap { $0 as? KiriDocument } }
    /// Changed documents that the person let go (Don't Save).
    private static var discarded: [KiriDocument] = []

    /// Everything is on disk.
    private static func leave() {
        keeping = true
        for document in discarded { document.dropRecoveryCopy() }
        KeptCopies.keep(documents.filter { !$0.isPassing })
        for window in DocumentWindow.all {
            // AppKit brings back the document that shows, whatever it is.
            if let shown = window.tabs.selectedTab, shown.document.isPassing {
                if let other = window.tabs.list.first(where: { !$0.document.isPassing }) {
                    window.tabs.select(other)
                } else {
                    window.isRestorable = false
                }
            }
            window.invalidateRestorableState()
        }
        for document in documents { document.invalidateRestorableState() }
        // In case the quit ends in a way that nobody is told of.
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { stay() }
    }

    /// Kiri goes on after all.
    private static func stay() {
        guard keeping else { return }
        keeping = false
        discarded = []
        for window in DocumentWindow.all { window.isRestorable = true }
    }

    /// - Parameter done: true once Kiri can go. False when the person
    ///   pressed Cancel, or a quit is on its way already.
    private static func prepare(then done: @escaping (Bool) -> Void) {
        guard current == nil else { done(false); return }
        discarded = []
        let preparation = Preparation(documents: { documents }) { ready, discarded in
            current = nil
            self.discarded = discarded
            done(ready)
        }
        current = preparation
        preparation.start()
    }

    // MARK: The Apple event

    /// AppKit's own handler of the quit event, and what it is given.
    private static var appKit: (handler: AEEventHandlerUPP, refcon: UnsafeMutableRawPointer?)?

    /// Kiri's handler goes in front of AppKit's. (Once launching is over:
    /// AppKit's is there then.)
    static func start() {
        var handler: AEEventHandlerUPP?
        var refcon: UnsafeMutableRawPointer?
        let suite = AEEventClass(kCoreEventClass), quit = AEEventID(kAEQuitApplication)
        guard appKit == nil, AEGetEventHandler(suite, quit, &handler, &refcon, false) == noErr, let handler else { return }
        appKit = (handler, refcon)
        AEInstallEventHandler(suite, quit, { event, reply, _ in
            nonisolated(unsafe) let event = event, reply = reply
            return MainActor.assumeIsolated { SessionQuit.asked(by: event, reply: reply) }
        }, nil, false)
    }

    /// macOS asks Kiri to quit. The answer waits until the copies are
    /// written: a logout goes on, or stops, by it.
    private static func asked(by event: UnsafePointer<AppleEvent>?, reply: UnsafeMutablePointer<AppleEvent>?) -> OSErr {
        guard let appKit else { return OSErr(errAEEventNotHandled) }
        if ReopenAtLaunch.keepsSession, !keeping {
            var answer: Bool?
            prepare { answer = $0 }
            while answer == nil {
                if let event = NSApp.nextEvent(matching: .any, until: Date(timeIntervalSinceNow: 0.05), inMode: .default, dequeue: true) {
                    NSApp.sendEvent(event)
                }
            }
            guard answer == true else { return OSErr(userCanceledErr) }
            leave()
        }
        return appKit.handler(event, reply, appKit.refcon)
    }

    #if DEBUG || KIRI_SELFTEST
    /// Makes each recovery copy of a quit take longer, and fail.
    static var selfTestDelay: TimeInterval = 0
    static var selfTestFails: ((KiriDocument) -> Bool)?
    static var selfTestPanel: KeepingPanel? { current?.panel }
    #endif
}

/// The work before a quit: the questions, then the copies, one after
/// another, with the panel when that takes a while.
private final class Preparation {
    /// How long the copies may take before the panel shows.
    private static let patience: TimeInterval = 0.5
    /// How long a save that is on its way to a host may take. Its text has
    /// a recovery copy too.
    private static let hostPatience: TimeInterval = 10

    private let documents: () -> [KiriDocument]
    private let done: (Bool, [KiriDocument]) -> Void
    private var discarded: [KiriDocument] = []
    private var over = false
    private var showsPanel: Timer?
    private(set) var panel: KeepingPanel?
    private let progress = KeepingProgress()
    /// How often each document's copy was written: one that is never up to
    /// date is asked about in the end.
    private var tries: [ObjectIdentifier: Int] = [:]

    init(documents: @escaping () -> [KiriDocument], done: @escaping (Bool, [KiriDocument]) -> Void) {
        self.documents = documents
        self.done = done
    }

    func start() {
        for document in documents() { document.endTyping() }
        ask(documents().filter(\.asksAtQuit)) { [self] in
            let waiting = documents().filter { needsCopy($0) }.count
            guard waiting > 0 || isBusy else { finish(true); return }
            progress.total = max(waiting, 1)
            let timer = Timer(timeInterval: Self.patience, repeats: false) { _ in
                MainActor.assumeIsolated { [weak self] in self?.showPanel() }
            }
            RunLoop.main.add(timer, forMode: .common)
            showsPanel = timer
            copyNext()
        }
    }

    private func finish(_ ready: Bool) {
        guard !over else { return }
        over = true
        showsPanel?.invalidate()
        panel?.close()
        panel = nil
        done(ready, ready ? discarded : [])
    }

    /// Runs `action` a little later. A timer, not a block of the main queue:
    /// it also comes while AppKit waits in a loop of its own.
    private func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in MainActor.assumeIsolated { action() } }
        RunLoop.main.add(timer, forMode: .common)
    }

    // MARK: Questions

    /// Asks about each document in turn (Save, Don't Save, Cancel). Cancel
    /// ends the quit.
    private func ask(_ list: [KiriDocument], then next: @escaping () -> Void) {
        guard let document = list.first else { next(); return }
        CloseQuestion.ask(document) { [self] yes in
            guard yes else { finish(false); return }
            if document.isDocumentEdited { discarded.append(document) }
            ask(Array(list.dropFirst()), then: next)
        }
    }

    // MARK: Copies

    private func needsCopy(_ document: KiriDocument) -> Bool {
        document.needsRecoveryCopy && !discarded.contains { $0 === document }
    }

    /// Something is being written already, by an earlier save.
    private var isBusy: Bool { documents().contains { $0.isWriting || $0.remote?.isSaving == true } }

    private func copyNext() {
        guard !over else { return }
        guard let document = documents().first(where: { needsCopy($0) }) else { waitForSaves(); return }
        // (AppKit would hold the main thread until the other one is written.)
        guard !document.isWriting else { after(0.02) { [self] in copyNext() }; return }
        let tried = tries[ObjectIdentifier(document), default: 0]
        guard tried < 20 else { askAbout(document); return }
        tries[ObjectIdentifier(document)] = tried + 1
        #if DEBUG || KIRI_SELFTEST
        if SessionQuit.selfTestFails?(document) == true { askAbout(document); return }
        if SessionQuit.selfTestDelay > 0 { after(SessionQuit.selfTestDelay) { [self] in copy(document) }; return }
        #endif
        copy(document)
    }

    private func copy(_ document: KiriDocument) {
        guard !over else { return }
        document.keepRecoveryCopy { [self] error in
            guard !over else { return }
            if error != nil { askAbout(document); return }
            progress.done = min(progress.done + 1, progress.total)
            // (The panel draws its progress in between.)
            after(0) { [self] in copyNext() }
        }
    }

    /// Its copy could not be written: only the person can say what becomes of it.
    private func askAbout(_ document: KiriDocument) {
        showsPanel?.invalidate()
        panel?.close()
        panel = nil
        ask([document]) { [self] in copyNext() }
    }

    /// Every copy is there. A save that is under way ends first.
    private func waitForSaves(since start: Date = Date()) {
        guard !over else { return }
        guard isBusy, documents().contains(where: \.isWriting) || Date().timeIntervalSince(start) < Self.hostPatience else {
            finish(true)
            return
        }
        after(0.05) { [self] in
            if documents().contains(where: { needsCopy($0) }) { copyNext() } else { waitForSaves(since: start) }
        }
    }

    private func showPanel() {
        guard !over, panel == nil else { return }
        let panel = KeepingPanel(progress) { [weak self] in self?.finish(false) }
        self.panel = panel
        panel.show()
    }
}

/// How far the copies are.
@Observable final class KeepingProgress {
    var done = 0
    var total = 1
}

/// "Keeping your unsaved text…", while a quit writes the recovery copies.
final class KeepingPanel {
    private let window: NSPanel
    let progress: KeepingProgress
    let cancel: () -> Void

    init(_ progress: KeepingProgress, cancel: @escaping () -> Void) {
        self.progress = progress
        self.cancel = cancel
        window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: KeepingView.width, height: 120),
                         styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        let host = NSHostingController(rootView: AppearanceRoot { KeepingView(progress: progress, cancel: cancel) })
        host.sizingOptions = [.preferredContentSize]
        window.contentViewController = host
        window.title = KeepingView.title
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.hidesOnDeactivate = false
        window.level = .modalPanel
        window.setContentSize(host.view.fittingSize)
    }

    /// In the middle of the front window, or of the screen.
    func show() {
        window.center()
        if let front = DocumentWindow.front?.frame {
            window.setFrameOrigin(NSPoint(x: front.midX - window.frame.width / 2, y: front.midY - window.frame.height / 2))
        }
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window.close() }

    #if DEBUG || KIRI_SELFTEST
    var selfTestWindow: NSWindow { window }
    #endif
}

private struct KeepingView: View {
    static let width: CGFloat = 340
    static let title = "Keeping your unsaved text…"
    let progress: KeepingProgress
    let cancel: () -> Void
    @Environment(\.honeyAppearance) private var appearance
    @Environment(\.accessibilityReduceMotion) private var reduce

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(Self.title)
                .font(.honey(.headline, weight: .bold))
                .accessibilityAddTraits(.isHeader)
            ProgressView(value: Double(progress.done), total: Double(progress.total))
                .progressViewStyle(.linear)
                .tint(Color.honeyAccent)
                .accessibilityLabel("Documents kept")
                .accessibilityValue("\(progress.done) of \(progress.total)")
                .animation(HoneyMotion(appearance, systemReduced: reduce).quick, value: progress.done)
            HStack(spacing: 10) {
                Text("\(progress.done) of \(progress.total)")
                    .font(.honey(.subheadline)).monospacedDigit().foregroundStyle(Color.honeyMuted)
                Spacer(minLength: 8)
                Button("Cancel", action: cancel)
                    .buttonStyle(.honeyGlass)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 18)
        .frame(width: Self.width)
        .honeyCanvas()
    }
}
