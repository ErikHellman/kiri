#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import SwiftUI

/// Symbolic links (`SymbolicLinks`): what opens at once, what asks, and what
/// is only told, from every place that opens a file. `-KiriLinksTest YES`, in
/// a launch with any small file, runs these. Links on a host are in
/// `RemoteSelfTest`.
///
/// The questions are answered by `SymbolicLinks.askedForTests`, except in
/// `linkPanel`, which has the real panel.
extension SelfTest {
    private static var linksStarted = false
    /// What was asked or told since the last look, and the answer.
    private static var notices: [LinkNotice] = []
    private static var saysOpen = true

    static func linkFlags() -> Bool {
        if let state = UserDefaults.standard.string(forKey: "KiriLinksShow") {
            guard !linksStarted else { return true }
            linksStarted = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { Task { @MainActor in await showLinks(state) } }
            return true
        }
        guard UserDefaults.standard.bool(forKey: "KiriLinksTest") else { return false }
        guard !linksStarted else { return true }
        linksStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await linkStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE links")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    /// Made-up files: a folder "kiri" with links that lead to each kind of place.
    private struct LinkFixture {
        let base: URL
        var root: URL { base.appendingPathComponent("kiri") }

        func at(_ path: String) -> URL { root.appendingPathComponent(path) }
        func beside(_ path: String) -> URL { base.appendingPathComponent(path) }
        func text(_ url: URL) -> String? { try? String(contentsOf: url, encoding: .utf8) }
        func destination(_ url: URL) -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: url.path) }

        init?(_ name: String) {
            let files = FileManager.default
            base = files.temporaryDirectory.appendingPathComponent("\(name)-\(getpid())").standardizedFileURL
            try? files.removeItem(at: base)
            let texts = [
                "kiri/AGENTS.md": "# Agents\n", "kiri/docs/deep/guide.md": "# Guide\n", "kiri/docs/index.md": "# Index\n",
                "kiri/README.md": "# Kiri\n\n[agents](CLAUDE.md) [notes](notes.md)\n", "kiri/Package.swift": "// swift-tools-version: 6.2\n",
                "shared/shared-notes.md": "# Shared\n", "shared/kiri-assets/logo.txt": "logo\n", "shared/tool": "#!/bin/sh\n",
                "kiri-old/near.md": "# Near\n", "home/zshrc": "alias k=kiri\n",
            ]
            let links = [
                "kiri/CLAUDE.md": "AGENTS.md", "kiri/chain.md": "docs/up.md", "kiri/docs/up.md": "../CLAUDE.md", "kiri/guide": "docs/deep",
                "kiri/notes.md": "../shared/shared-notes.md", "kiri/assets": "../shared/kiri-assets", "kiri/old-plan.txt": "../shared/gone/old-plan.txt",
                "kiri/loop-a": "loop-b", "kiri/loop-b": "loop-a", "kiri/near.md": "../kiri-old/near.md", "kiri/program.md": "../shared/tool",
                "home/.zshrc": "zshrc", "home/.vimrc": "../shared/shared-notes.md",
            ]
            do {
                for (path, text) in texts {
                    let url = base.appendingPathComponent(path)
                    try files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try Data(text.utf8).write(to: url)
                }
                for (path, target) in links {
                    try files.createSymbolicLink(atPath: base.appendingPathComponent(path).path, withDestinationPath: target)
                }
                try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: base.appendingPathComponent("shared/tool").path)
            } catch { return nil }
        }

        func remove() { try? FileManager.default.removeItem(at: base) }
    }

    private static func linkDocument(_ url: URL) -> KiriDocument? {
        NSDocumentController.shared.documents.first { $0.fileURL?.standardizedFileURL == url.standardizedFileURL } as? KiriDocument
    }

    private static func took() -> [LinkNotice] {
        defer { notices = [] }
        return notices
    }

    private static func folderWindow(_ root: URL, _ work: () -> Void) async -> DocumentNSWindow? {
        let before = Set(DocumentWindow.all.map(ObjectIdentifier.init))
        work()
        var window: DocumentNSWindow?
        _ = await wait {
            window = DocumentWindow.all.first { !before.contains(ObjectIdentifier($0)) && FolderSessions.session(for: $0)?.root.url.path == root.path }
            return window != nil
        }
        await settle(300)
        return window
    }

    private static func pick(_ url: URL, keep: Bool = false, in window: NSWindow) async {
        await withCheckedContinuation { done in
            SidebarOpen.open(url, keep: keep, from: window) { _ in done.resume() }
        }
        await settle()
    }

    /// Closes the tabs of the test's files, except the one that stays.
    private static func closeLinkTabs(_ window: DocumentNSWindow, _ f: LinkFixture) async {
        for tab in window.tabs.list where tab.document.fileURL?.path.hasPrefix(f.base.path) == true && tab.document.fileURL?.lastPathComponent != "README.md" {
            tab.document.updateChangeCount(.changeCleared)
            window.tabs.close(tab.id)
        }
        await settle(150)
    }

/// The badge as it is drawn: the gap is around it, and the rest of the
    /// icon stays. (16 x 14 pt is the box of an icon in a row.)
    private static func linkBadgePicture() {
        let renderer = ImageRenderer(content: Color.red.frame(width: 16, height: 14).linkBadge(.link).padding(6))
        renderer.scale = 4
        guard let image = renderer.cgImage else { return report(false, "the badge is drawn") }
        let picture = NSBitmapImageRep(cgImage: image)
        func alpha(_ x: Double, _ y: Double) -> CGFloat { picture.colorAt(x: Int((x + 6) * 4), y: Int((y + 6) * 4))?.alphaComponent ?? -1 }
        // Its center is at (3, 12), and the gap is between 4.5 and 5.5 pt from there.
        let badge = alpha(0.5, 12), gap = alpha(6.54, 8.46), icon = [alpha(8, 7), alpha(11, 5), alpha(12, 12), alpha(3, 4)]
        report(badge > 0.9 && gap < 0.2 && icon.allSatisfy { $0 > 0.9 }, "the badge cuts only its gap out of the icon (\(badge), \(gap), \(icon))")
    }

        private static func linkStage() async {
        linkBadgePicture()
        guard let f = LinkFixture("kiri-links-test") else { return report(false, "the files of the link checks") }
        SymbolicLinks.askedForTests = { notices.append($0); return saysOpen }
        defer {
            SymbolicLinks.askedForTests = nil
            f.remove()
        }
        guard let window = await folderWindow(f.root, { KiriCLI.open(KiriCLI.Request(entries: [.folder(f.root)])) }),
              let session = FolderSessions.session(for: window) else { return report(false, "a folder window for the links") }
        // (A tab that stays: the window closes with its last one.)
        await pick(f.at("README.md"), keep: true, in: window)
        await linkRows(session, f)
        await linksInside(window, session, f)
        await linksOutside(window, session, f)
        await linkFolders(window, session, f)
        await linksBroken(window, f)
        await linkNames(window, session, f)
        await linksFromElsewhere(window, session, f)
        await linksSlow(window, session, f)
        await linkCommand(window, f)
        await linkPanel(window, f)
    }

    // MARK: The sidebar

    private static func linkRows(_ session: FolderSession, _ f: LinkFixture) async {
        let nodes = Dictionary(session.root.children.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        report(nodes["CLAUDE.md"]?.isLink == true && nodes["AGENTS.md"]?.isLink == false && nodes["assets"]?.isLink == true
            && nodes["assets"]?.isDirectory == false && nodes["old-plan.txt"]?.isLink == true && nodes["docs"]?.isLink == false,
               "the tree knows its links, also broken ones and those to folders")
        let links = session.links
        for name in ["CLAUDE.md", "notes.md", "assets", "guide", "old-plan.txt", "loop-a", "chain.md"] { links.appeared(f.at(name)) }
        let known = await wait { links.targets.count >= 7 }
        func words(_ name: String) -> String? { links.targets[f.at(name)]?.words(from: links.root, home: NSHomeDirectory()) }
        report(known && links.targets[f.at("assets")]?.target == .folder && links.targets[f.at("old-plan.txt")]?.target == .missing
            && links.targets[f.at("loop-a")]?.target == .loop, "where they lead is found after the rows show")
        report(words("CLAUDE.md") == "Symbolic link to AGENTS.md" && words("chain.md") == "Symbolic link to AGENTS.md"
            && words("guide") == "Symbolic link to docs/deep" && words("notes.md")?.hasSuffix("/shared/shared-notes.md") == true
            && words("old-plan.txt")?.hasPrefix("Broken symbolic link to /") == true,
               "in words: inside from the folder, else the whole path (\(words("notes.md") ?? "none"))")
        let missing = [LinkBadge.link, .broken].filter { NSImage(systemSymbolName: $0.symbol, accessibilityDescription: nil) == nil }
        report(missing.isEmpty, "this macOS has the symbols of the badges")
        let menu = SidebarMenu.groups(for: .folderLink(f.at("assets")), session: session, window: nil).flatMap { $0 }.map(\.title)
        report(menu == [SidebarMenu.openInNewWindow, SidebarMenu.reveal, SidebarMenu.copyPath, SidebarMenu.copyRelativePath, SidebarMenu.rename],
               "the menu of a link to a folder (\(menu))")
        SidebarFiles.copy("")
        SidebarMenu.groups(for: .file(f.at("notes.md")), session: session, window: nil).flatMap { $0 }.first { $0.title == SidebarMenu.copyPath }?.action()
        report(SidebarFiles.pasteboard.string(forType: .string) == f.at("notes.md").path, "Copy Path copies the path of the link itself")

        // The target goes, and comes back: the row follows.
        let target = f.at("AGENTS.md"), kept = f.at("AGENTS.kept")
        try? FileManager.default.moveItem(at: target, to: kept)
        let broke = await wait { links.targets[f.at("CLAUDE.md")]?.isBroken == true }
        try? FileManager.default.moveItem(at: kept, to: target)
        let mended = await wait { links.targets[f.at("CLAUDE.md")]?.isBroken == false }
        report(broke && mended, "a link whose target goes away shows as broken, until it is back (\(broke), \(mended))")
    }

    private static func linksInside(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        await pick(f.at("CLAUDE.md"), in: window)
        let doc = linkDocument(f.at("AGENTS.md"))
        report(doc != nil && linkDocument(f.at("CLAUDE.md")) == nil && window.tabs.selectedTab?.document === doc
            && window.tabs.selectedTab?.document.displayName == "AGENTS.md" && took().isEmpty,
               "a link to a file of the folder opens that file at once, in a tab with its name (\(window.tabs.selectedTab?.document.displayName ?? "none"))")
        await pick(f.at("chain.md"), in: window)
        await pick(f.at("AGENTS.md"), keep: true, in: window)
        let count = NSDocumentController.shared.documents.filter { $0.fileURL?.lastPathComponent == "AGENTS.md" }.count
        report(count == 1 && window.tabs.list.filter { $0.document.displayName == "AGENTS.md" }.count == 1 && took().isEmpty,
               "a chain of links, and the file itself, show that same tab")

        // A save keeps the link.
        guard let doc, let tab = DocumentWindow.tab(of: doc) else { return report(false, "the tab of the target") }
        tab.controller.textView?.insertText("New. ", replacementRange: NSRange(location: 0, length: 0))
        await settle()
        doc.save(nil)
        let saved = await wait { !doc.isDocumentEdited && f.text(f.at("AGENTS.md"))?.hasPrefix("New. ") == true }
        report(saved && f.destination(f.at("CLAUDE.md")) == "AGENTS.md" && f.destination(f.at("chain.md")) == "docs/up.md",
               "a save writes the real file, and the link stays a link")
        await closeLinkTabs(window, f)
    }

    private static func linksOutside(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        let shared = f.beside("shared/shared-notes.md")
        saysOpen = false
        await pick(f.at("notes.md"), in: window)
        let asked = took()
        report(asked.count == 1 && asked[0].asks && asked[0].title == "Open “shared-notes.md” from outside this folder?"
            && asked[0].text == "“notes.md” is a symbolic link. It opens this file, which is not in the folder “kiri”:"
            && SymbolicLink.realPath(shared.path).map { TabNames.abbreviatingHome($0, home: NSHomeDirectory()) } == asked[0].path,
               "a link out of the folder asks first, with the path (\(asked.first?.title ?? "nothing"), \(asked.first?.path ?? ""))")
        report(linkDocument(shared) == nil, "Cancel opens nothing")
        saysOpen = true
        // Both clicks of a double-click, before the answer.
        await withCheckedContinuation { done in
            SidebarOpen.open(f.at("notes.md"), keep: false, from: window)
            SidebarOpen.open(f.at("notes.md"), keep: true, from: window) { _ in done.resume() }
        }
        await settle(200)
        let tab = linkDocument(shared).flatMap { DocumentWindow.tab(of: $0) }
        report(took().count == 1 && tab != nil && tab.map(PreviewTabs.isPreview) == false, "a double-click asks once, and the tab is there to stay")
        await pick(f.at("notes.md"), in: window)
        report(took().isEmpty && window.tabs.selectedTab === tab, "a target that is open in a tab shows without a question")
        await closeLinkTabs(window, f)

        saysOpen = false
        await pick(f.at("near.md"), in: window)
        report(took().first?.asks == true, "a folder beside it whose name starts the same is outside (kiri-old)")
        saysOpen = true

        // To the side, and in a new window.
        await withCheckedContinuation { done in
            SidebarOpen.open(f.at("notes.md"), keep: true, from: window, keyboard: .editor, toSide: .sidebar) { _ in done.resume() }
        }
        report(took().count == 1 && linkDocument(shared) != nil, "Open to the Side asks, too")
        await closeLinkTabs(window, f)
        SidebarFiles.openInNewWindow(f.at("notes.md"), isDirectory: false, from: window)
        _ = await wait { linkDocument(shared) != nil }
        await settle(200)
        let new = linkDocument(shared).flatMap { DocumentWindow.window(of: $0) }
        report(took().count == 1 && new != nil && new !== window, "and Open in New Window, once")
        if let new { await closeLinkTabs(new, f) }
        window.makeKeyAndOrderFront(nil)
    }

    private static func linkFolders(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        await pick(f.at("guide"), in: window)
        await settle(200)
        report(took().isEmpty && session.expanded.contains(f.at("docs")) && session.cursor?.path == f.at("docs/deep").path
            && !session.expanded.contains { $0.path == f.at("docs/deep").path },
               "a link to a folder in the tree opens the tree down to it, with the keyboard on it (\(session.cursor?.lastPathComponent ?? "none"))")
        saysOpen = false
        await pick(f.at("assets"), in: window)
        let asked = took()
        report(asked.count == 1 && asked[0].isFolder && asked[0].title == "Open the folder “kiri-assets” in a new window?"
            && asked[0].text == "“assets” is a symbolic link. It opens this folder, which is not in the folder “kiri”:", "a link to another folder asks")
        saysOpen = true
        let assets = f.beside("shared/kiri-assets")
        let new = await folderWindow(assets) { SidebarOpen.open(f.at("assets"), keep: false, from: window) }
        report(new != nil && took().count == 1 && FolderSessions.session(for: window) === session, "and opens it in a folder window of its own, once")
        new?.performClose(nil)
        await settle(200)
        window.makeKeyAndOrderFront(nil)
    }

    private static func linksBroken(_ window: DocumentNSWindow, _ f: LinkFixture) async {
        let count = NSDocumentController.shared.documents.count
        await pick(f.at("old-plan.txt"), in: window)
        let told = took()
        report(told.count == 1 && !told[0].asks && told[0].title == "“old-plan.txt” is a broken link"
            && told[0].text == "The file that this symbolic link points to does not exist:" && told[0].path.hasSuffix("/shared/gone/old-plan.txt"),
               "a broken link is told, with the path it points to (\(told.first?.path ?? "nothing"))")
        await pick(f.at("loop-a"), in: window)
        report(took().first.map { !$0.asks && $0.text.contains("leads back") } == true, "and a link that leads back to itself")
        report(NSDocumentController.shared.documents.count == count, "neither opens anything")
    }

    private static func linkNames(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        // The target is open and edited: the link has its own name to change.
        await pick(f.at("CLAUDE.md"), keep: true, in: window)
        session.beginRename(f.at("CLAUDE.md"), in: window)
        session.commitEdit("GEMINI.md")
        let renamed = await wait { f.destination(f.at("GEMINI.md")) == "AGENTS.md" }
        report(renamed && f.destination(f.at("CLAUDE.md")) == nil && f.text(f.at("AGENTS.md")) != nil
            && linkDocument(f.at("AGENTS.md")) != nil && linkDocument(f.at("GEMINI.md")) == nil,
               "Rename… gives the link another name: its target and the target's tab keep theirs")
        session.beginRename(f.at("GEMINI.md"), in: window)
        session.commitEdit("old-plan.txt")
        report(session.editProblem?.contains("already in this folder") == true && f.destination(f.at("old-plan.txt")) != nil, "the name of a broken link is taken")
        session.commitEdit("CLAUDE.md")
        let back = await wait { f.destination(f.at("CLAUDE.md")) == "AGENTS.md" }
        report(back, "and back")
        SidebarFiles.reveal(f.at("notes.md"))
        report(SidebarFiles.revealed.last == f.at("notes.md"), "Reveal in Finder shows the link itself")
        await closeLinkTabs(window, f)
    }

    // MARK: Other places

    private static func linksFromElsewhere(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        let shared = f.beside("shared/shared-notes.md")
        // By name through the document controller, as Finder and Open Recent do.
        var failure: Error?
        let opened: NSDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: f.at("chain.md"), display: true) { document, _, error in
                failure = error
                done.resume(returning: document)
            }
        }
        report(opened === linkDocument(f.at("AGENTS.md")) && opened != nil && failure == nil && took().isEmpty,
               "the document controller opens the real file, and macOS has nothing to say (\(failure.map { "\($0)" } ?? "no error"))")
        saysOpen = false
        let code: CocoaError.Code? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: f.at("notes.md"), display: true) { _, _, error in
                done.resume(returning: (error as? CocoaError)?.code)
            }
        }
        report(code == .userCancelled && took().count == 1 && linkDocument(shared) == nil, "on Cancel it says that the person cancelled")
        saysOpen = true
        let back: NSDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.reopenDocument(for: f.at("notes.md"), withContentsOf: f.at("notes.md"), display: false) { document, _, _ in
                done.resume(returning: document)
            }
        }
        report(back?.fileURL?.standardizedFileURL == shared && took().isEmpty, "what a launch brings back asks nothing")
        back?.close()
        LastOpened.open(.init(file: f.at("notes.md")))
        _ = await wait { linkDocument(shared) != nil }
        report(linkDocument(shared) != nil && took().isEmpty, "nor does the last file")
        await settle(200)
        if let other = linkDocument(shared).flatMap({ DocumentWindow.window(of: $0) }) { await closeLinkTabs(other, f) }
        window.makeKeyAndOrderFront(nil)

        // A drop.
        FileDrop.open([f.at("notes.md"), f.at("CLAUDE.md")], in: window)
        _ = await wait { linkDocument(shared) != nil && linkDocument(f.at("AGENTS.md")) != nil }
        report(linkDocument(shared) != nil && linkDocument(f.at("AGENTS.md")) != nil && took().count == 1, "dropped links open their files, and ask for the one outside")
        await settle(200)
        await closeLinkTabs(window, f)

        // A link in a document.
        var launched: [URL] = [], questions: [String] = []
        DocumentLink.openedForTests = { launched.append($0) }
        DocumentLink.askedForTests = { questions.append($0.title); return false }
        DocumentLink.open(f.at("CLAUDE.md"), from: window)
        _ = await wait { !launched.isEmpty }
        report(launched.count == 1 && took().isEmpty && questions.isEmpty, "a link in a document to a symbolic link in the folder opens")
        DocumentLink.open(f.at("notes.md"), from: window)
        _ = await wait { launched.count == 2 }
        report(launched.count == 2 && took().count == 1 && questions.isEmpty, "one that leads out asks once")
        DocumentLink.open(f.at("program.md"), from: window)
        _ = await wait { !questions.isEmpty }
        report(launched.count == 2 && took().isEmpty && questions.count == 1 && questions[0].contains("“tool”"),
               "“program.md” that leads to a program asks about the program (\(questions))")
        DocumentLink.openedForTests = nil
        DocumentLink.askedForTests = nil

        // The palette.
        session.index.refresh()
        _ = await wait { session.index.hasRead && session.index.paths.contains("CLAUDE.md") }
        let index = session.index
        report(index.links.contains("CLAUDE.md") && !index.links.contains("AGENTS.md") && index.paths.contains("notes.md")
            && !index.paths.contains("assets") && index.badge(of: "notes.md") == .link && index.badge(of: "old-plan.txt") == .broken, "the list of all files knows which are links (\(index.links.sorted()), of \(index.paths))")
        if let palette = window.tabs.selectedTab?.model.palette {
            palette.toggle()
            palette.text = "CLAUDE"
            _ = await wait { palette.rows.contains { $0.title == "CLAUDE.md" } }
            let row = palette.rows.first { $0.title == "CLAUDE.md" }
            report(row?.link == .link && row?.spoken.contains("symbolic link") == true, "a link has the badge in the palette, and says so")
            palette.text = "notes"
            _ = await wait { palette.rows.contains { $0.title == "notes.md" } }
            if let row = palette.rows.first(where: { $0.title == "notes.md" }) { palette.run(row) }
            _ = await wait { linkDocument(shared) != nil }
            report(took().count == 1 && linkDocument(shared) != nil, "and asks before it leads out of the folder (\(palette.rows.map(\.id)))")
            if palette.isOpen { palette.close() }
        }
        await settle(200)
        await closeLinkTabs(window, f)
    }

    /// A target whose disk takes its time.
    private static func linksSlow(_ window: DocumentNSWindow, _ session: FolderSession, _ f: LinkFixture) async {
        SymbolicLinks.selfTestDelay = 0.6
        let clock = ContinuousClock(), start = clock.now
        SidebarOpen.open(f.at("notes.md"), keep: false, from: window)
        let took1 = clock.now - start
        await pick(f.at("Package.swift"), in: window)
        report(took1 < .milliseconds(100) && linkDocument(f.at("Package.swift")) != nil, "a slow target doesn't hold up Kiri (\(took1))")
        await settle(900)
        SymbolicLinks.selfTestDelay = nil
        report(took().isEmpty && linkDocument(f.beside("shared/shared-notes.md")) == nil, "and a file that was clicked meanwhile is what the person wants: nothing asks")
        await closeLinkTabs(window, f)
    }

    // MARK: The kiri command

    private static func linkCommand(_ window: DocumentNSWindow, _ f: LinkFixture) async {
        let shared = f.beside("shared/shared-notes.md")
        let cli = KiriCLI.requestDirectory.appendingPathComponent("links-test-\(getpid())")
        try? FileManager.default.createDirectory(at: cli, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cli) }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
        func run(_ entries: [KiriCLI.Request.Entry], new: Bool = false, marker name: String) async -> URL {
            let marker = cli.appendingPathComponent(name)
            FileManager.default.createFile(atPath: marker.path, contents: Data())
            await withCheckedContinuation { done in
                KiriCLI.open(KiriCLI.Request(newWindow: new, waitMarker: marker, entries: entries)) { done.resume() }
            }
            await settle(200)
            return marker
        }

        saysOpen = false
        var marker = await run([.file(f.at("notes.md"), line: 0, column: 0)], marker: "cancel.wait")
        var ended = await wait(2) { !exists(marker) }
        report(ended && took().count == 1 && linkDocument(shared) == nil, "kiri --wait ends on Cancel")
        marker = await run([.file(f.at("old-plan.txt"), line: 0, column: 0)], marker: "broken.wait")
        ended = await wait(2) { !exists(marker) }
        report(ended && took().count == 1 && !exists(f.beside("shared/gone")) && f.destination(f.at("old-plan.txt")) != nil,
               "and on a broken link, which stays what it is: no file is made")
        saysOpen = true
        marker = await run([.file(f.at("notes.md"), line: 1, column: 2)], marker: "open.wait")
        let waits = exists(marker)
        let tab = linkDocument(shared).flatMap { DocumentWindow.tab(of: $0) }
        report(waits && took().count == 1 && tab?.window === window, "on Open it waits for the real file's tab")
        report(tab?.controller.textView?.selectedRange().location == 1, "which opens at the line and column that were asked for")
        await closeLinkTabs(window, f)
        ended = await wait(2) { !exists(marker) }
        report(ended, "and ends when that closes")

        // No folder is open: the one that the link is in counts.
        _ = await run([.file(f.beside("home/.zshrc"), line: 0, column: 0)], new: true, marker: "same.wait")
        report(took().isEmpty && linkDocument(f.beside("home/zshrc")) != nil, "without a folder, a target beside the link opens at once")
        if let new = linkDocument(f.beside("home/zshrc")).flatMap({ DocumentWindow.window(of: $0) }) { await closeLinkTabs(new, f) }
        saysOpen = false
        _ = await run([.file(f.beside("home/.vimrc"), line: 0, column: 0)], new: true, marker: "other.wait")
        let asked = took()
        report(asked.count == 1 && asked[0].title == "Open “shared-notes.md”?" && asked[0].text == "“.vimrc” is a symbolic link. It opens this file in another folder:",
               "any other place asks (\(asked.first?.text ?? "nothing"))")
        saysOpen = true

        // A folder by a link, and one that only has a link above it.
        let assets = f.beside("shared/kiri-assets")
        let new = await folderWindow(assets) { KiriCLI.open(KiriCLI.Request(entries: [.folder(f.at("assets"))])) }
        report(new != nil && took().count == 1, "a link to a folder asks, and opens the real one")
        new?.performClose(nil)
        await settle(200)
        window.makeKeyAndOrderFront(nil)
        _ = await run([.file(f.at("assets/logo.txt"), line: 0, column: 0)], marker: "above.wait")
        report(took().isEmpty && NSDocumentController.shared.documents.contains { $0.fileURL?.lastPathComponent == "logo.txt" },
               "a link above a file is no reason to ask")
        let outcome: SymbolicLinks.Outcome = await withCheckedContinuation { done in
            SymbolicLinks.follow(URL(fileURLWithPath: "/tmp", isDirectory: true), in: nil, on: nil) { done.resume(returning: $0) }
        }
        report(took().isEmpty && outcome != .stopped, "nor are the links that macOS itself has (/tmp)")
        for document in NSDocumentController.shared.documents where document.fileURL?.lastPathComponent == "logo.txt" { document.close() }
        await settle(200)
    }

    // MARK: The panel

    private static func linkPanel(_ window: DocumentNSWindow, _ f: LinkFixture) async {
        SymbolicLinks.askedForTests = nil
        defer { SymbolicLinks.askedForTests = { notices.append($0); return saysOpen } }
        let shared = f.beside("shared/shared-notes.md")
        window.makeKeyAndOrderFront(nil)
        SidebarOpen.open(f.at("notes.md"), keep: false, from: window)
        _ = await wait { window.attachedSheet != nil }
        func buttons(_ view: NSView?) -> [NSButton] {
            guard let view else { return [] }
            return (view as? NSButton).map { [$0] } ?? view.subviews.flatMap(buttons)
        }
        func box(_ view: NSView?) -> LinkTargetBox? {
            guard let view else { return nil }
            return (view as? LinkTargetBox) ?? view.subviews.lazy.compactMap(box).first
        }
        let all = buttons(window.attachedSheet?.contentView)
        let open = all.first { $0.title == "Open" }, cancel = all.first { $0.title == "Cancel" }
        let sheet = window.attachedSheet
        report(sheet?.defaultButtonCell === open?.cell && open != nil && cancel?.keyEquivalent == "\u{1b}",
               "the question is a sheet: Return is Open, Escape is Cancel (\(sheet?.firstResponder.map { "\(type(of: $0))" } ?? "none") has the keyboard)")
        let target = box(window.attachedSheet?.contentView)
        let path = target?.subviews.compactMap { $0 as? NSTextField }.first { $0.isSelectable }
        report(target?.frame.width == LinkTargetBox.width && path?.stringValue.hasSuffix("/shared/shared-notes.md") == true,
               "with a box that has the path, which can be selected (\(target?.frame.width ?? 0) pt)")
        await press("Cancel", on: window)
        await settle(100)
        report(linkDocument(shared) == nil, "Cancel in it opens nothing")
        SidebarOpen.open(f.at("notes.md"), keep: false, from: window)
        _ = await wait { window.attachedSheet != nil }
        // (A window in the background takes no Return.)
        (window.attachedSheet?.defaultButtonCell?.controlView as? NSButton)?.performClick(nil)
        let opened = await wait { linkDocument(shared) != nil }
        report(opened, "and the button of Return opens the file")
        await settle(200)
        await closeLinkTabs(window, f)
        SidebarOpen.open(f.at("old-plan.txt"), keep: false, from: window)
        _ = await wait { window.attachedSheet != nil }
        report(buttons(window.attachedSheet?.contentView).filter { !$0.title.isEmpty }.map(\.title) == ["OK"], "a broken link has only OK")
        await press("OK", on: window)
        report(SymbolicLinks.alert(LinkNotice(link: "x", to: SymbolicLink(path: "/" + String(repeating: "long-name/", count: 90) + "y", target: .file),
                                              folder: nil, home: "/")).accessoryView.map { $0.frame.height < 200 } == true, "a path of a thousand letters scrolls")
        window.performClose(nil)
        await settle(200)
    }

    // MARK: For pictures

    /// -KiriLinksShow sidebar | file | folder | broken | palette: brings that
    /// up with made-up files and leaves it, and prints its windows' numbers.
    private static func showLinks(_ state: String) async {
        guard let f = LinkFixture("kiri-links-show") else { return }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { f.remove() }
        }
        guard let window = await folderWindow(f.root, { KiriCLI.open(KiriCLI.Request(entries: [.folder(f.root)])) }) else { return }
        await pick(f.at("CLAUDE.md"), keep: true, in: window)
        switch state {
        case "file": SidebarOpen.open(f.at("notes.md"), keep: false, from: window)
        case "folder": SidebarOpen.open(f.at("assets"), keep: false, from: window)
        case "broken": SidebarOpen.open(f.at("old-plan.txt"), keep: false, from: window)
        case "palette":
            window.tabs.selectedTab?.model.palette.toggle()
            window.tabs.selectedTab?.model.palette.text = ".md"
        default: break
        }
        await settle(1500)
        print("SHOW \(window.windowNumber) \(window.attachedSheet?.windowNumber ?? 0)")
        fflush(stdout)
    }
}
#endif
