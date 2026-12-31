#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import Network

/// `-KiriAITest YES`: Ask AI, in files of the test's own in the temporary
/// folder. Nothing of it asks a real model: a function answers for Apple's,
/// and a small server on this Mac (127.0.0.1) for the person's own.
extension SelfTest {
    static func askAIStage(_ window: NSWindow) async {
        let domain = Bundle.main.bundleIdentifier ?? ""
        let prefsBefore = UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("kiri-ai-test-\(getpid())")
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: base)
            AIKeychain.selfTestClean()
        }
        // (Not FoundationModels itself: macOS 27 loads it with Writing Tools.)
        report(!AppleModelPlugin.isLoaded, "KiriAI.framework is not loaded at launch")
        guard let tab = await openAITab(base.appendingPathComponent("notes.md")) else {
            report(false, "the Ask AI test's file opens")
            return
        }
        if let window = tab.window { FrontEditor.shared.selfTestMain(window) }
        await noticeChecks(tab)
        await selectionChecks(tab)
        await documentChecks(tab)
        await problemChecks(tab)
        await serverChecks(tab)
        await aiFolderChecks(base.appendingPathComponent("garden"))
        AISettings.shared.testStart(mode: nil)
        AIAssistant.modelForTests = nil
        AppleModelPlugin.stateForTests = nil
        report((UserDefaults.standard.persistentDomain(forName: domain)?.keys.sorted() ?? []) == prefsBefore, "Ask AI's test saved no preference")
        tab.document.updateChangeCount(.changeCleared)
        closeTab(of: tab.document)
        window.orderFront(nil)
    }

    private static let text = "# Notes\n\nThe server keep readings for a year.\nIt runs on one Mac.\n\nLast line.\n"

    static func aiWait(_ seconds: Double = 8, until done: () -> Bool) async -> Bool {
        let clock = ContinuousClock(), start = clock.now
        while clock.now - start < .seconds(seconds) {
            if done() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return done()
    }

    private static func openAITab(_ url: URL) async -> DocumentTab? {
        try? Data(text.utf8).write(to: url)
        let doc: NSDocument? = await withCheckedContinuation { c in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { d, _, _ in c.resume(returning: d) }
        }
        guard let doc else { return nil }
        _ = await aiWait { DocumentWindow.tab(of: doc)?.window != nil && isShowing(doc) }
        guard let tab = DocumentWindow.tab(of: doc) else { return nil }
        _ = tab.window?.makeFirstResponder(tab.container.textView)
        await settle(100)
        return tab
    }

    private static func menuItem() async -> NSMenuItem? {
        await settle(250)
        guard let main = NSApp.mainMenu else { return nil }
        updateMenu(main)
        return main.item(withTitle: "Edit")?.submenu?.item(withTitle: AIAssistant.title)
    }

    private static func select(_ words: String, in tab: DocumentTab) {
        let view = tab.container.textView
        view.setSelectedRange((view.string as NSString).range(of: words))
    }

    /// Asks, and waits for what comes of it.
    static func ask(_ instruction: String, _ tab: DocumentTab) async {
        let ai = tab.model.ai
        if ai.phase != .prompt { ai.open() }
        ai.instruction = instruction
        ai.send()
        _ = await aiWait { ai.phase != .working }
        await settle(60)
    }

    // MARK: The first use

    private static func noticeChecks(_ tab: DocumentTab) async {
        let ai = tab.model.ai, settings = AISettings.shared, view = tab.container.textView
        settings.testStart(mode: nil)
        AppleModelPlugin.stateForTests = .available
        let item = await menuItem()
        report(item?.isEnabled == true && item?.keyEquivalent == "k"
               && item?.keyEquivalentModifierMask.intersection(.deviceIndependentFlagsMask) == [.option, .command],
               "Edit ▸ Ask AI… is there before anybody chose, on ⌥⌘K (\(item?.keyEquivalent ?? "none"))")
        ai.open()
        await settle(300)
        await wakeAccessibility()
        let names = tab.window.map { accessibilityElements(of: $0).map(\.name) } ?? []
        report(ai.notice == .turnOnApple && settings.mode == nil && names.contains("Turn On") && names.contains("Not now, Escape"),
               "its first use shows the notice, and turns nothing on (\(ai.phase))")
        view.cancelOperation(nil)
        let gone = await menuItem() == nil
        report(!ai.isOpen && settings.mode == .off && gone, "Escape says no: off, and no command in the menu (\(settings.mode?.rawValue ?? "nil"), \(gone))")
        ai.open()
        report(!ai.isOpen, "and its key does nothing")

        settings.testStart(mode: nil)
        AppleModelPlugin.stateForTests = .turnedOff
        ai.open()
        report(ai.notice == .openSettings(.turnedOff), "without Apple's model the notice says what is missing")
        var opened = false
        ai.acceptNotice { opened = true }
        report(opened && !ai.isOpen && settings.mode == nil, "and goes to the settings, where the person chooses")

        AppleModelPlugin.stateForTests = .available
        ai.open()
        ai.acceptNotice {}
        report(settings.mode == .apple && ai.phase == .prompt, "Turn On goes on to the prompt (\(ai.phase))")
        ai.close()
    }

    // MARK: A selection

    private static func selectionChecks(_ tab: DocumentTab) async {
        let ai = tab.model.ai, view = tab.container.textView
        var asked: AIRequest?
        AIAssistant.countedForTests = []
        AIAssistant.modelForTests = { request, progress in
            asked = request
            progress(AIProgress(text: "The server"))
            try await Task.sleep(for: .milliseconds(150))
            return "The server keeps readings for a year."
        }
        let line = "The server keep readings for a year."
        select(line, in: tab)
        ai.open()
        await settle(300)
        let below = ai.anchor?.bottom ?? 0
        let bottom = tab.controller.lineBottom(at: (text as NSString).range(of: line).location) ?? 0
        report(ai.selectedLines == 1 && below > 0 && abs(below - (bottom - tab.container.scrollView.contentView.bounds.minY)) < 1,
               "the prompt opens under the selected text (\(below))")
        await wakeAccessibility()
        let field = tab.window?.firstResponder is NSTextView && tab.window?.firstResponder !== view
        report(field, "with the keyboard in it")
        await ask("correct it", tab)
        report(asked?.text == line && asked?.isWholeDocument == false, "the model gets the selected text and no more")
        let marks = ai.review?.rows.filter { $0.kind != .kept }.map { row in row.marks.map { (row.text as NSString).substring(with: NSRange($0)) } }
        report(ai.phase == .review && marks == [["keep"], ["keeps"]], "the review marks the word that changed (\(marks ?? []))")
        report(view.string == text && !tab.document.isDocumentEdited, "and the document is as it was")
        await wakeAccessibility()
        let names = tab.window.map { accessibilityElements(of: $0).map(\.name) } ?? []
        report(names.contains("Accept") && names.contains("Discard") && names.contains("Ask Again"), "with Accept, Discard and Ask Again")

        view.cancelOperation(nil)
        report(!ai.isOpen && view.string == text, "Escape discards it")

        await ask("correct it", tab)
        ai.accept()
        let changed = text.replacingOccurrences(of: "keep ", with: "keeps ")
        let isEdited = await aiWait(2) { tab.document.isDocumentEdited }
        report(view.string == changed && tab.document.text == changed && isEdited && !ai.isOpen, "Accept makes the change")
        report((view.string as NSString).substring(with: view.selectedRange()) == "The server keeps readings for a year.", "the new text is selected")
        report(view.undoManager?.undoActionName == AIAssistant.actionName, "it is an edit called Ask AI (\(view.undoManager?.undoActionName ?? ""))")
        view.undoManager?.undo()
        await settle(100)
        report(view.string == text && tab.document.text == text, "one undo takes it back")
        report(AIAssistant.countedForTests == ["apple discarded", "apple accepted"], "each result is counted (\(AIAssistant.countedForTests))")
    }

    // MARK: The whole document

    private static func documentChecks(_ tab: DocumentTab) async {
        let ai = tab.model.ai, view = tab.container.textView
        var asked: AIRequest?
        AIAssistant.modelForTests = { request, _ in
            asked = request
            return "A server on one Mac."
        }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        ai.open()
        await settle(200)
        report(ai.selectedLines == nil && ai.anchor == nil, "without a selection the prompt is at the top of the document")
        await ask("summarize it", tab)
        report(asked?.text == text && asked?.isWholeDocument == true && ai.placement == .caret && ai.review?.removed == 0,
               "new text goes to the caret and takes nothing away (\(ai.placement.map(\.rawValue) ?? "-"))")
        ai.put(at: .end)
        _ = await aiWait { ai.review?.rows.first?.text == "Last line." }
        ai.accept()
        await settle(100)
        report(view.string == text + "\nA server on one Mac.\n", "or to the end, when the person says so")
        view.undoManager?.undo()
        await settle(100)

        AIAssistant.modelForTests = { request, _ in request.text.replacingOccurrences(of: "one Mac", with: "a Mac") }
        view.setSelectedRange(NSRange(location: 0, length: 0))
        await ask("reword it", tab)
        report(ai.placement == .document && ai.review?.removed == 1 && ai.review?.added == 1, "a changed document replaces only the line that differs")
        ai.accept()
        await settle(100)
        report(view.string == text.replacingOccurrences(of: "one Mac", with: "a Mac"), "and Accept does that")
        view.undoManager?.undo()
        await settle(100)
        report(view.string == text, "with one undo")
    }

    // MARK: What goes wrong

    private static func problemChecks(_ tab: DocumentTab) async {
        let ai = tab.model.ai, view = tab.container.textView
        select("Last line.", in: tab)
        AIAssistant.modelForTests = { _, _ in throw AIProblem.refused }
        await ask("change it", tab)
        report(ai.phase == .prompt && ai.problem == .refused && ai.instruction == "change it", "a refusal is said in the prompt, which keeps the request")
        AIAssistant.modelForTests = { request, _ in request.text }
        await ask("change it", tab)
        report(ai.problem == .unchanged, "the same text again is no change")

        var ended = false
        AIAssistant.modelForTests = { _, _ in
            do { try await Task.sleep(for: .seconds(30)) } catch { ended = true; throw error }
            return ""
        }
        ai.instruction = "write"
        ai.send()
        await settle(100)
        report(ai.phase == .working, "a request runs")
        ai.escape()
        let stopped = await aiWait(2) { ended }
        report(ai.phase == .prompt && ai.problem == nil && stopped, "Escape stops it, and the prompt stays")
        ai.send()
        await settle(100)
        view.insertText("Another line.", replacementRange: view.selectedRange())
        report(ai.phase == .prompt && ai.problem == .textChanged, "an edit of the document ends it (\(ai.phase))")
        view.undoManager?.undo()
        await settle(100)
        ai.close()
        report(view.string == text, "and nothing of it is in the document")

        tab.setTextPreview(true)
        await settle(300)
        let item = await menuItem()
        report(item?.isEnabled == false, "Ask AI… is off while a preview shows")
        tab.setTextPreview(false)
        await settle(200)
    }

    // MARK: The person's own server

    private static func serverChecks(_ tab: DocumentTab) async {
        guard let server = AITestServer(), let other = AITestServer() else {
            report(false, "a server for the test")
            return
        }
        defer {
            server.stop()
            other.stop()
        }
        _ = await aiWait { server.port != 0 && other.port != 0 }
        let ai = tab.model.ai, address = "127.0.0.1:\(server.port)"
        AISettings.shared.testStart(mode: .server, address: address, model: "test-model")
        AIAssistant.modelForTests = { _, _ in report(false, "Apple's model is not asked in the server's place"); return "" }
        guard let place = AIServerAddress(address) else { return }
        report(await AIKeychain.keep("secret-1", for: place), "the API key goes in the Keychain (the test's own service)")
        select("Last line.", in: tab)

        server.answer = .stream(["{\"choices\":[{\"delta\":{\"reasoning_content\":\"hm\"}}]}", "{\"choices\":[{\"delta\":{\"content\":\"The last \"}}]}",
                                 "{\"choices\":[{\"delta\":{\"content\":\"line.\"},\"finish_reason\":\"stop\"}]}", "[DONE]"])
        await ask("say it better", tab)
        report(ai.phase == .review && ai.review?.rows.last(where: { $0.kind == .added })?.text == "The last line.",
               "the server's answer comes in parts and shows as a review (\(ai.problem?.text ?? "\(ai.phase)"))")
        let got = server.requests.last ?? ""
        report(got.hasPrefix("POST /v1/chat/completions ") && got.contains("Authorization: Bearer secret-1") && got.contains("\"model\":\"test-model\"")
               && got.contains("Last line.") && !got.contains("readings") && !got.contains("notes.md"),
               "it gets the request, the selected text and the key, and not the rest of the file or its name")
        ai.accept()
        await settle(100)
        report(tab.container.textView.string.hasSuffix("The last line.\n"), "Accept makes the change")
        tab.container.textView.undoManager?.undo()
        await settle(100)

        server.answer = .whole("200 OK", "{\"choices\":[{\"message\":{\"content\":\"At once.\"},\"finish_reason\":\"stop\"}]}")
        await ask("again", tab)
        report(ai.phase == .review, "an answer that doesn't come in parts is good too")
        ai.discard()

        let problems: [(AITestServer.Answer, AIProblem, String)] = [
            (.whole("401 Unauthorized", "{}"), .wrongKey, "a wrong key"),
            (.whole("404 Not Found", "{}"), .notFound(place.name), "a wrong address"),
            (.whole("500 Oops", "{\"error\":{\"message\":\"out of memory\"}}"), .server("out of memory"), "the server's own words"),
            (.stream(["{\"choices\":[{\"delta\":{\"content\":\"The la\"}}]}"]), .answerCut, "an answer that ends too early"),
        ]
        for (answer, problem, name) in problems {
            server.answer = answer
            await ask("again", tab)
            report(ai.phase == .prompt && ai.problem == problem, "\(name) is said (\(ai.problem?.text ?? "\(ai.phase)"))")
        }

        server.answer = .redirect("http://127.0.0.1:\(other.port)/v1/chat/completions")
        await ask("again", tab)
        report(ai.phase == .prompt && ai.problem != nil && other.requests.isEmpty, "a redirect to another server is not followed: nothing goes there (\(other.requests.count))")
        report(await AIKeychain.key(for: place) == "secret-1", "the key is still there")
        if let elsewhere = AIServerAddress("127.0.0.1:\(other.port)") {
            report(await AIKeychain.key(for: elsewhere) == nil, "and another server has none")
        }

        server.answer = .whole("200 OK", "{\"data\":[{\"id\":\"one\"},{\"id\":\"two\"}]}")
        let client = AIServerClient(address: place, key: nil)
        report((try? await client.models()) == ["one", "two"] && server.requests.last?.contains("Authorization") == false, "the models are listed, without a key when there is none")

        server.stop()
        await settle(100)
        await ask("again", tab)
        report(ai.problem == .noAnswer(place.name), "a server that is off is said, and nothing else is asked (\(ai.problem?.text ?? "\(ai.phase)"))")
        ai.close()
        report(tab.container.textView.string == text, "the document is as it was")
    }
}

/// An HTTP server on this Mac that answers each request as it is told.
final class AITestServer {
    enum Answer {
        case whole(String, String)
        case stream([String])
        case redirect(String)
    }

    var answer = Answer.whole("404 Not Found", "")
    /// What the next requests get, before `answer`.
    var script: [Answer] = []
    private(set) var requests: [String] = []
    private let listener: NWListener
    private var open: [NWConnection] = []
    var port: UInt16 { listener.port?.rawValue ?? 0 }

    init?() {
        let parameters = NWParameters.tcp
        // (Only this Mac reaches it, so macOS asks nothing.)
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated {
                self?.open.append(connection)
                connection.start(queue: .main)
                self?.read(connection, Data())
            }
        }
        listener.start(queue: .main)
    }

    func stop() {
        listener.cancel()
        for connection in open { connection.cancel() }
    }

    /// Until the body is as long as the head says.
    private func read(_ connection: NWConnection, _ before: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated {
                guard let self, let data else { return }
                let all = before + data
                let text = String(decoding: all, as: UTF8.self)
                guard let head = text.range(of: "\r\n\r\n") else { return self.read(connection, all) }
                let length = text[..<head.lowerBound].split(separator: "\r\n").first { $0.lowercased().hasPrefix("content-length:") }
                    .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
                guard text[head.upperBound...].utf8.count >= length else { return self.read(connection, all) }
                self.requests.append(text)
                Task { await self.respond(connection) }
            }
        }
    }

    private func respond(_ connection: NWConnection) async {
        func send(_ text: String) { connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in }) }
        switch script.isEmpty ? answer : script.removeFirst() {
        case .whole(let status, let body):
            send("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)")
        case .redirect(let place):
            send("HTTP/1.1 307 Temporary Redirect\r\nLocation: \(place)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
        case .stream(let parts):
            send("HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nConnection: close\r\n\r\n")
            for part in parts {
                try? await Task.sleep(for: .milliseconds(40))
                send("data: \(part)\n\n")
            }
        }
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in })
    }
}
#endif
