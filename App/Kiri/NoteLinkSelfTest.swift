#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import KiriMarkdown

/// Links to notes in a Markdown preview (`NoteLink`), clicked in the page:
/// in a folder window and in a file alone. `-KiriNoteLinkTest YES`, in a
/// launch with any small file, runs these.
extension SelfTest {
    private static var noteLinksStarted = false

    static func noteLinkFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriNoteLinkTest") else { return false }
        guard !noteLinksStarted else { return true }
        noteLinksStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await noteLinkStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE notelink")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    private static func openNote(_ url: URL) async -> DocumentTab? {
        let document: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        guard let tab = document.flatMap({ DocumentWindow.tab(of: $0) }) else { return nil }
        tab.setTextPreview(true)
        _ = await wait { tab.markdownPreview?.isReady == true }
        return tab
    }

    /// Clicks the link that shows `label` in the preview of `tab`.
    private static func click(_ label: String, in tab: DocumentTab) async {
        guard let web = tab.markdownPreview?.webView else { return }
        _ = await pageJSON(web, "[...document.querySelectorAll('a')].find(a => a.textContent === '\(label)').click(); return {};")
    }

    private static func noteTab(_ url: URL) -> DocumentTab? {
        NSDocumentController.shared.document(for: url).flatMap { DocumentWindow.tab(of: $0) }
    }

    private static func noteLinkStage() async {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-note-link-test-\(getpid())").standardizedFileURL
        let root = dir.appendingPathComponent("notes")
        let lines = (1...80).map { "Line \($0) of the plan.\n" }.joined(separator: "\n")
        let home = """
            # Home

            [[plan]] and [[Plan#Second Part|the second part]], [[#Far Below]], [[Deep]], [[Missing Note]],
            [[Data.pdf]], [[../outside]] and `[[code]]`

            \(lines)
            ## Far below

            \(lines)
            """
        let files = ["Home.md": home, "Plan.md": "# Plan\n\n\(lines)\n## Second part\n\n\(lines)", "sub/one/Deep.md": "# Deep\n\n[[Home]]\n",
                     "Data.pdf": "x", "../outside.md": "# Outside\n"]
        for (name, text) in files {
            let url = root.appendingPathComponent(name).standardizedFileURL
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data(text.utf8).write(to: url)
        }
        defer {
            DocumentLink.askedForTests = nil
            try? FileManager.default.removeItem(at: dir)
        }
        await noteLinksAlone(root)
        await noteLinksInAFolder(root)
    }

    /// A file without a folder window: only what is beside it.
    private static func noteLinksAlone(_ root: URL) async {
        guard let tab = await openNote(root.appendingPathComponent("Home.md")) else { return report(false, "a note opens") }
        await click("Deep", in: tab)
        _ = await wait { tab.linkNotice != nil }
        report(tab.linkNotice?.contains("“Deep” beside this file") == true && noteTab(root.appendingPathComponent("sub/one/Deep.md")) == nil,
               "without a folder, a note in another folder isn't looked for, and a message says so (\(tab.linkNotice ?? "none"))")

        await click("plan", in: tab)
        _ = await wait { noteTab(root.appendingPathComponent("Plan.md"))?.markdownPreview?.isReady == true }
        let plan = noteTab(root.appendingPathComponent("Plan.md"))
        report(plan?.showsTextPreview == true && plan?.markdownPreview?.isReady == true && tab.linkNotice == nil,
               "a click opens the note beside the file on its preview, whatever the capitals, and the message goes")
        report(plan?.window === tab.window && plan !== tab, "in a tab of the same window")
        if let plan { plan.window?.tabs.close(plan.id) }
        await settle(200)
        tab.window?.tabs.select(tab)
        await settle(200)

        await click("the second part", in: tab)
        _ = await wait { (noteTab(root.appendingPathComponent("Plan.md"))?.markdownPreview?.topLine ?? 0) > 100 }
        let line = noteTab(root.appendingPathComponent("Plan.md"))?.markdownPreview?.topLine ?? 0
        report(line == 163, "a link to a heading opens the note there (line \(line) of 163)")

        // The note is open: the tab comes forward, at the heading again.
        if let web = noteTab(root.appendingPathComponent("Plan.md"))?.markdownPreview?.webView {
            _ = await pageJSON(web, "window.scrollTo(0, 0); return {};")
        }
        tab.window?.tabs.select(tab)
        await settle(300)
        let tabs = tab.window?.tabs.list.count
        await click("the second part", in: tab)
        _ = await wait { tab.window?.tabs.selectedTab !== tab }
        var y = 0.0
        for _ in 0..<40 where y < 100 {
            await settle(50)
            guard let web = noteTab(root.appendingPathComponent("Plan.md"))?.markdownPreview?.webView else { break }
            y = await pageJSON(web, "return { y: window.scrollY };")?["y"] as? Double ?? 0
        }
        report(y > 100 && tab.window?.tabs.list.count == tabs, "a note that is open comes forward at the heading, in no second tab (at \(y))")
        tab.window?.tabs.select(tab)
        await settle(200)

        // A heading of the same file.
        await click("Far Below", in: tab)
        var top = 0.0
        for _ in 0..<40 where top < 100 {
            await settle(50)
            guard let web = tab.markdownPreview?.webView else { break }
            top = await pageJSON(web, "return { y: window.scrollY };")?["y"] as? Double ?? 0
        }
        report(top > 100 && tab.window?.tabs.selectedTab === tab, "a link to a heading of the same file goes there in the page (at \(top))")

        // A file of another kind asks, as other links do.
        var asked: [String] = []
        DocumentLink.askedForTests = { asked.append($0.title); return false }
        await click("Data.pdf", in: tab)
        _ = await wait { !asked.isEmpty }
        report(asked.first?.contains("Data.pdf") == true, "a link to a file that isn't text asks first (\(asked))")
        for tab in tab.window?.tabs.list ?? [] where tab.document.place?.path.hasPrefix(root.path) == true { tab.window?.tabs.close(tab.id) }
        await settle(300)
    }

    /// In a folder window: any folder in it, and nothing outside it.
    private static func noteLinksInAFolder(_ root: URL) async {
        KiriCLI.open(KiriCLI.Request(entries: [.folder(root)]))
        var window: DocumentNSWindow?
        _ = await wait {
            window = DocumentWindow.all.first { FolderSessions.session(for: $0)?.root.url.path == root.path }
            return window != nil
        }
        guard let window, let session = FolderSessions.session(for: window) else { return report(false, "a folder window for the notes") }
        await settle(300)
        let home: DocumentTab? = await withCheckedContinuation { done in
            SidebarOpen.open(root.appendingPathComponent("Home.md"), keep: true, from: window) { _ in
                done.resume(returning: noteTab(root.appendingPathComponent("Home.md")))
            }
        }
        guard let home else { return report(false, "a note opens in the folder window") }
        home.setTextPreview(true)
        _ = await wait { home.markdownPreview?.isReady == true }
        report(!session.index.hasRead, "the files of the folder aren't read before a click needs them")

        await click("Deep", in: home)
        let deep = root.appendingPathComponent("sub/one/Deep.md")
        _ = await wait { noteTab(deep)?.markdownPreview?.isReady == true }
        report(noteTab(deep)?.window === window && session.index.hasRead, "a click finds the note in any folder of the window's folder")
        if let tab = noteTab(deep) {
            await click("Home", in: tab)
            _ = await wait { window.tabs.selectedTab === home }
            report(window.tabs.selectedTab === home, "and a link in it leads back up to a note at the top")
        }
        window.tabs.select(home)
        await settle(200)

        await click("../outside", in: home)
        _ = await wait { home.linkNotice != nil }
        report(home.linkNotice?.contains("in this folder") == true && noteTab(root.deletingLastPathComponent().appendingPathComponent("outside.md")) == nil,
               "a link doesn't lead out of the folder (\(home.linkNotice ?? "none"))")
        await click("Missing Note", in: home)
        _ = await wait { home.linkNotice?.contains("Missing Note") == true }
        report(home.linkNotice == "There is no note “Missing Note” in this folder.", "a note that isn't there is told, and nothing opens (\(home.linkNotice ?? "none"))")

        // It is made after that: the list of files is read again.
        try? Data("# Now\n".utf8).write(to: root.appendingPathComponent("sub/Missing Note.md"))
        await click("Missing Note", in: home)
        let made = root.appendingPathComponent("sub/Missing Note.md")
        _ = await wait { noteTab(made) != nil }
        report(noteTab(made) != nil && home.linkNotice == nil, "a note made a moment ago is found")
        await settle(300)
    }
}
#endif
