#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// The part of `-KiriAITest YES` with a folder: what the model on the
/// person's own server can read there, and changes of several files. The
/// folder is the test's own, with a repository, and the server is on this Mac.
extension SelfTest {
    private static let secret = "honeybee-42"

    /// A folder with files that the model may read, and files that it may not.
    private static func makeGarden(_ root: URL) -> Bool {
        let files = [
            "notes.md": "# Garden\n\nThe hive is warm.\n", "Sources/Bee.swift": "struct Bee {\n    var honey = 1\n}\n",
            "Sources/Hive.swift": "let first = Bee().honey\n", ".gitignore": "ignored.txt\nout/\n", "ignored.txt": secret, "out/made.txt": secret,
            ".env": secret, ".config/keys.txt": secret, "big.txt": secret + String(repeating: "a", count: AIFolderRules.longestFile),
        ]
        for (path, text) in files {
            let file = root.appendingPathComponent(path)
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: file)
        }
        try? (Data(secret.utf8) + Data([0, 1, 2])).write(to: root.appendingPathComponent("picture.bin"))
        // Outside of the folder, and links in it that lead there and to a hidden file.
        let outside = root.deletingLastPathComponent().appendingPathComponent("outside.txt")
        try? Data(secret.utf8).write(to: outside)
        try? FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link.txt"), withDestinationURL: outside)
        try? FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link2.txt"), withDestinationURL: root.appendingPathComponent(".env"))
        return runGit(["init", "-q"], in: root)
    }

    private static func calls(_ calls: [(AITool, [String: String])]) -> AITestServer.Answer {
        let list = calls.enumerated().map { place, call in
            let arguments = (try? JSONEncoder().encode(call.1)).map { String(decoding: $0, as: UTF8.self) } ?? ""
            return ["index": place, "id": "call-\(place)", "type": "function",
                    "function": ["name": call.0.rawValue, "arguments": arguments]] as [String: Any]
        }
        let chunk: [String: Any] = ["choices": [["delta": ["tool_calls": list], "finish_reason": "tool_calls"] as [String: Any]]]
        return .stream([String(decoding: (try? JSONSerialization.data(withJSONObject: chunk)) ?? Data(), as: UTF8.self), "[DONE]"])
    }

    private static let finished = AITestServer.Answer.stream(["{\"choices\":[{\"delta\":{\"content\":\"Done\"},\"finish_reason\":\"stop\"}]}", "[DONE]"])

    /// The Ask AI that shows a review now, and its tab.
    private static func reviewed(_ window: DocumentNSWindow, _ name: String) async -> DocumentTab? {
        _ = await aiWait { window.tabs.selectedTab.map { $0.document.fileURL?.lastPathComponent == name && $0.model.ai.phase == .review } ?? false }
        await settle(100)
        return window.tabs.selectedTab.flatMap { $0.document.fileURL?.lastPathComponent == name && $0.model.ai.phase == .review ? $0 : nil }
    }

    static func aiFolderChecks(_ root: URL) async {
        guard makeGarden(root), let server = AITestServer() else {
            report(false, "a folder and a server for the test")
            return
        }
        defer { server.stop() }
        _ = await aiWait { server.port != 0 }
        KiriCLI.open(KiriCLI.Request(entries: [.folder(root), .file(root.appendingPathComponent("notes.md"), line: 0, column: 0)]))
        func found() -> DocumentNSWindow? {
            DocumentWindow.all.first { FolderSessions.session(for: $0)?.root.url.lastPathComponent == "garden" && $0.tabs.selectedTab?.document.fileURL != nil }
        }
        _ = await aiWait { found() != nil }
        guard let window = found(), let tab = window.tabs.selectedTab else {
            report(false, "the test's folder opens")
            return
        }
        FrontEditor.shared.selfTestMain(window)
        _ = await aiWait { isShowing(tab.document) }
        AISettings.shared.testStart(mode: .server, address: "127.0.0.1:\(server.port)", model: "test-model")
        let ai = tab.model.ai
        ai.open()
        report(ai.folderName == "garden", "with a folder the prompt names it (\(ai.folderName ?? "-"))")
        ai.close()
        await readChecks(tab, server)
        await changeChecks(tab, window, server)
        for document in documents(in: window) {
            document.updateChangeCount(.changeCleared)
            closeTab(of: document)
        }
        _ = await aiWait(3) { !DocumentWindow.all.contains(window) }
    }

    // MARK: What the model can read

    private static func readChecks(_ tab: DocumentTab, _ server: AITestServer) async {
        let ai = tab.model.ai, view = tab.container.textView, start = server.requests.count
        view.setSelectedRange(NSRange(location: 0, length: (view.string as NSString).length))
        let paths = [".env", ".config/keys.txt", "ignored.txt", "out/made.txt", "big.txt", "picture.bin", "link.txt", "link2.txt", "../outside.txt",
                     "/etc/hosts", "Sources/../.env"]
        server.script = [calls([(.search, ["query": secret])]), calls([(.search, ["query": ""])]), calls(paths.map { (.read, ["path": $0]) }),
                         calls([(.read, ["path": "Sources/Bee.swift"])]), finished]
        await ask("find the honey", tab)
        let sent = server.requests.dropFirst(start).map(\.self)
        report(sent.count == 5 && ai.problem == .unchanged, "the model searches and reads until it is done, and “Done” is no text (\(sent.count), \(ai.problem?.text ?? "\(ai.phase)"))")
        report(sent.first?.contains("\"name\":\"propose_change\"") == true, "it is told of the tools")
        let last = sent.last ?? ""
        report(last.contains("var honey = 1") && last.contains("Sources/Hive.swift"), "it can read a file of the folder and see the names of others")
        // (Its own question is in the conversation, and nothing else with it.)
        let leaks = last.components(separatedBy: secret).count - 1
        report(leaks == 1, "but no file that is hidden, ignored by git, too big, not a text or outside of the folder (\(leaks))")
        let refused = last.components(separatedBy: "there is no such file").count - 1
        report(refused == paths.count, "each of these is refused (\(refused) of \(paths.count))")
        report(!last.contains("ignored.txt\\n") && !last.contains("out/made.txt\\n"), "nor are their names in the list")
        ai.close()

        server.script = [.stream(["{\"choices\":[{\"delta\":{\"content\":\"CANNOT: there is no such file.\"},\"finish_reason\":\"stop\"}]}", "[DONE]"])]
        await ask("add the key", tab)
        report(ai.phase == .prompt && ai.problem == .says("there is no such file."), "why the model did nothing is said in the prompt (\(ai.problem?.text ?? "\(ai.phase)"))")

        // A server that can't do tools gets the text alone.
        let before = server.requests.count
        server.script = [.whole("400 Bad Request", "{\"error\":{\"message\":\"tools are not supported\"}}"),
                         .stream(["{\"choices\":[{\"delta\":{\"content\":\"# Bees\"},\"finish_reason\":\"stop\"}]}", "[DONE]"])]
        await ask("reword it", tab)
        report(ai.phase == .review && server.requests.count == before + 2 && server.requests.last?.contains("\"tools\"") == false,
               "a server that refuses tools is asked about the text alone (\(ai.problem?.text ?? "\(ai.phase)"))")
        ai.discard()
    }

    // MARK: Changes of several files

    private static func changeChecks(_ tab: DocumentTab, _ window: DocumentNSWindow, _ server: AITestServer) async {
        func propose(_ path: String, _ old: String, _ new: String) -> (AITool, [String: String]) {
            (.propose, ["path": path, "old_text": old, "new_text": new])
        }
        let all = [calls([propose("Sources/Bee.swift", "honey", "nectar"), propose("Sources/Hive.swift", "honey", "nectar"),
                          propose("notes.md", "hive", "bee hive")]), finished]
        guard let root = tab.document.fileURL?.deletingLastPathComponent() else { return }
        func onDisk(_ path: String) -> String { (try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)) ?? "" }
        AIAssistant.countedForTests = []
        server.script = all
        tab.container.textView.setSelectedRange(NSRange(location: 0, length: 0))
        await ask("rename honey to nectar", tab)
        report(tab.model.ai.phase == .review && tab.model.ai.batch?.place == "File 1 of 3" && tab.document.text.contains("The hive"),
               "changes of three files: the open one is looked at first (\(tab.model.ai.batch?.place ?? "-"))")
        tab.model.ai.accept()
        report(tab.document.text.contains("The bee hive"), "Accept changes it")
        guard let bee = await reviewed(window, "Bee.swift") else {
            report(false, "the next file opens as a tab with its review")
            return
        }
        report(bee.model.ai.batch?.place == "File 2 of 3" && bee.document.text.contains("honey"), "the next file opens as a tab, with its review and not yet changed")
        bee.model.ai.accept()
        let hive = await reviewed(window, "Hive.swift")
        report(bee.document.text.contains("var nectar") && bee.document.isDocumentEdited && onDisk("Sources/Bee.swift").contains("honey"),
               "an accepted change is an edit that isn't saved")
        hive?.model.ai.discard()
        await settle(150)
        report(hive?.document.text.contains("honey") == true && hive?.model.ai.isOpen == false, "a discarded one leaves the file as it was")
        report(AIAssistant.countedForTests == ["server accepted"], "the request counts once (\(AIAssistant.countedForTests))")
        bee.container.textView.undoManager?.undo()
        await settle(100)
        report(bee.document.text.contains("var honey"), "one undo in a file takes its change back")

        // Discard All leaves the rest, and the model reads what is on the screen and not saved.
        window.tabs.select(tab)
        await settle(200)
        let start = server.requests.count
        server.script = [calls([(.read, ["path": "notes.md"]), propose("notes.md", "bee hive", "hive"), propose("Sources/Bee.swift", "honey", "nectar")]), finished]
        await ask("change it back", tab)
        report(server.requests.dropFirst(start).last?.contains("The bee hive") == true, "the model reads an open file as it is in Kiri, not on disk")
        tab.model.ai.discardAll()
        await settle(300)
        report(window.tabs.selectedTab === tab && !tab.model.ai.isOpen && tab.document.text.contains("The bee hive"), "Discard All ends it, and opens no other file")
        report(onDisk("notes.md").contains("The hive"), "nothing was written to disk")
    }
}
#endif
