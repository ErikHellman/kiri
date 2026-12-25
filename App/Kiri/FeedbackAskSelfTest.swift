#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

extension SelfTest {
    private static let due = FeedbackAskPlan(days: 2, lastDay: FeedbackAskPlan.day(of: Date(), in: .current) - 1)

    /// `-KiriShowFeedbackAsk YES`: the question over the document, for a picture.
    static func showFeedbackAsk(in window: NSWindow) {
        FrontEditor.shared.selfTestMain(window)
        FeedbackAsk.shared.testStart(due)
        FeedbackAsk.shared.pause = 0
        FeedbackAsk.shared.fileOpened()
    }

    /// The one question for feedback (`FeedbackAsk`): on the third day it
    /// shows a moment after a file opens, once, without the keyboard;
    /// Escape closes it from the editor and from a picture's viewer, and an
    /// edit does; it goes along to another tab; it doesn't show over unsaved
    /// changes, find, the palette or a `kiri -w` document, nor after feedback
    /// was sent; Answer… opens the feedback window with the question. None
    /// of it writes a preference. `-KiriFeedbackAskTest YES` runs these.
    static func feedbackAskStage(_ window: NSWindow) async {
        let ask = FeedbackAsk.shared
        let domain = Bundle.main.bundleIdentifier ?? ""
        let keys = [Prefs.askDaysKey, Prefs.askLastDayKey, Prefs.askedKey]
        func saved() -> [String] {
            let all = UserDefaults.standard.persistentDomain(forName: domain) ?? [:]
            return keys.map { "\($0)=\(all[$0].map { "\($0)" } ?? "none")" }
        }
        let before = saved()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-ask-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        report(!ask.isTesting && ask.planForTests == FeedbackAskPlan(), "a test launch counts no days and reads none")
        ask.testStart(due)
        ask.pause = 0.8

        // A real file opens, on the third day.
        let first = folder.appendingPathComponent("first.txt")
        try? Data("one\ntwo\nthree\n".utf8).write(to: first)
        guard let tab = await openAskTab(first), let text = tab.controller.textView else { report(false, "a text file opens"); return }
        await settle(200)
        let focus = window.firstResponder
        report(!ask.shows(in: tab.model), "the question doesn't come together with the file")
        let came = await askWait { ask.shows(in: tab.model) }
        await settle(400)
        await wakeAccessibility()
        // (Words that are no control or heading are an element's value.)
        let words = accessibilityElements(of: window).flatMap { [$0.name, $0.value] }
        let missing = [FeedbackWindow.question, "You have used Kiri on three days. One sentence helps.", "Answer…", "Not now, Escape"]
            .filter { !words.contains($0) }
        report(came && missing.isEmpty, "on the third day the question shows a moment after a file opens (\(came), missing: \(missing))")
        report(window.firstResponder === focus && focus === text, "it leaves the keyboard in the text")
        report(ask.planForTests.isOver, "it counts as asked as soon as it shows")

        // Escape, as the window gets the key.
        await pressEscape(in: window)
        report(await askWait { !ask.shows(in: tab.model) } && text.string == "one\ntwo\nthree\n", "Escape closes it, and the text stays")
        report(await !asksNow(window), "it never comes back: the next file doesn't ask")
        report(ask.actionsForTests == [.shown, .dismiss], "shown and dismissed are counted once each (\(ask.actionsForTests))")

        await askMoments(tab, text, window)
        await askInOtherTabs(folder, tab, window)
        await askAnswer(window)

        // Someone who wrote already isn't asked.
        ask.testStart(due)
        ask.feedbackSent()
        report(await !asksNow(window), "after feedback was sent there is no question")
        report(saved() == before, "a test launch writes none of the question's preferences (\(saved()))")
    }

    /// The first edit ends it, and the moments that don't suit.
    private static func askMoments(_ tab: DocumentTab, _ text: NSTextView, _ window: NSWindow) async {
        let ask = FeedbackAsk.shared
        ask.testStart(due)
        ask.pause = 0.1
        let shown = await asksNow(window)
        text.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        await settle(100)
        report(shown && !ask.shows(in: tab.model), "the first character typed closes the question")

        ask.testStart(due)
        report(tab.document.isDocumentEdited, "the document has unsaved changes")
        let overEdited = await asksNow(window)
        text.undoManager?.undo()
        _ = await askWait { !tab.document.isDocumentEdited }
        report(!overEdited, "no question over unsaved changes")

        tab.model.find.perform(.show)
        await settle(200)
        let underFind = await asksNow(window)
        tab.model.find.close()
        report(!underFind, "no question while find is open")

        tab.model.palette.open()
        await settle(200)
        let underPalette = await asksNow(window)
        tab.model.palette.cancel()
        report(!underPalette, "no question while the palette is open")

        await settle(200)
        report(!ask.planForTests.isOver, "a moment that doesn't suit doesn't use the question up")
        let later = await asksNow(window)
        report(later, "the next file that opens tries again")
        ask.close()
    }

    /// Another tab takes it along; a picture's viewer; a commit message.
    private static func askInOtherTabs(_ folder: URL, _ tab: DocumentTab, _ window: NSWindow) async {
        let ask = FeedbackAsk.shared
        ask.testStart(due)
        ask.pause = 0.3
        let picture = folder.appendingPathComponent("picture.png")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 8, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        try? rep?.representation(using: .png, properties: [:])?.write(to: picture)
        guard let pictureTab = await openAskTab(picture) else { report(false, "a picture opens"); return }
        let over = await askWait { ask.shows(in: pictureTab.model) }
        await settle(300)
        await pressEscape(in: window)
        let closed = await askWait { !ask.shows(in: pictureTab.model) }
        report(over && closed, "it shows over a picture too, and Escape closes it there (\(over), \(closed))")

        ask.testStart(due)
        ask.pause = 0.1
        let again = await asksNow(window)
        (window as? DocumentNSWindow)?.tabs.select(tab)
        report(await askWait { again && ask.shows(in: tab.model) && !ask.shows(in: pictureTab.model) },
               "another tab that comes forward takes it along")
        ask.close()

        ask.testStart(due)
        let message = folder.appendingPathComponent("COMMIT_EDITMSG")
        try? Data("A message\n".utf8).write(to: message)
        let marker = folder.appendingPathComponent("marker")
        try? Data().write(to: marker)
        ask.pause = 0.6
        guard let messageTab = await openAskTab(message) else { report(false, "a commit message opens"); return }
        Waits.shared.add(marker: marker, documents: [messageTab.document])
        await settle(1000)
        report(!ask.shows(in: messageTab.model) && !ask.planForTests.isOver, "no question over a kiri -w document")
        messageTab.document.close()
        _ = await askWait { FrontEditor.shared.editor != nil && FrontEditor.shared.editor !== messageTab.model }
    }

    /// Answer…: the feedback window with the question, and the address.
    private static func askAnswer(_ window: NSWindow) async {
        let ask = FeedbackAsk.shared
        ask.testStart(due)
        ask.pause = 0.1
        guard await asksNow(window) else { report(false, "the question shows for Answer…"); return }
        await settle(300)
        await wakeAccessibility()
        accessibilityElements(of: window).first { $0.name == "Answer…" }?.press()
        let opened = await askWait { FeedbackWindow.isOpen }
        guard opened, let model = FeedbackWindow.model,
              let form = NSApp.windows.first(where: { $0.identifier?.rawValue == FeedbackWindow.windowID && $0.isVisible }) else {
            report(false, "Answer… opens the feedback window"); return
        }
        await settle(300)
        await wakeAccessibility()
        // The form's own words: the window behind them is called "Send Feedback" in every mode.
        let names = form.contentView.map { accessibilityElements(of: $0).map(\.name) } ?? []
        report(model.mode == .missing && names.contains(FeedbackWindow.question) && !names.contains("Send Feedback"),
               "Answer… opens the feedback window with the question as its title (\(model.mode))")
        report(FrontEditor.shared.editor.map { !ask.shows(in: $0) } ?? true, "and the question over the editor is gone")
        report(ask.actionsForTests == [.shown, .answer], "shown and answer are counted once each (\(ask.actionsForTests))")
        await typeKeys("\u{1b}", in: form, anywhere: true)
        report(await askWait { !FeedbackWindow.isOpen }, "Escape closes the feedback window")
    }

    /// Whether a file that opens now brings the question.
    private static func asksNow(_ window: NSWindow) async -> Bool {
        FeedbackAsk.shared.fileOpened()
        await settle(Int(FeedbackAsk.shared.pause * 1000) + 300)
        return FrontEditor.shared.editor.map { FeedbackAsk.shared.shows(in: $0) } ?? false
    }

    private static func askWait(until done: () -> Bool) async -> Bool {
        for _ in 0..<160 {
            if done() { return true }
            await settle(25)
        }
        return done()
    }

    private static func openAskTab(_ url: URL) async -> DocumentTab? {
        let document: NSDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in done.resume(returning: d) }
        }
        guard let document = document as? KiriDocument else { return nil }
        _ = await askWait { DocumentWindow.tab(of: document).map { FrontEditor.shared.editor === $0.model } ?? false }
        return DocumentWindow.tab(of: document)
    }

    /// As AppKit hands a key equivalent to the key window (a launch in the
    /// background has none).
    private static func pressEscape(in window: NSWindow) async {
        if let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                    windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                    charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53) {
            _ = window.performKeyEquivalent(with: e)
        }
        await settle(150)
    }
}
#endif
