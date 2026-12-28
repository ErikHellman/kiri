#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit

/// `-KiriAppMovedTest YES`: Kiri goes on when its app is moved, deleted or
/// put in the Trash while it runs. The test moves its own app away, so it
/// runs only from a copy in the temporary folder, and it moves the copy back
/// at the end. Then it uses, for the first time, what the app reads from its
/// resources only when it is needed: an untitled text saved as an SVG and its
/// preview, a file with a Tree-sitter grammar, and a diagram.
/// `-KiriAppMovedStay YES` leaves the app where it is, to compare.
/// `-KiriAppMovedStage <name>` runs one stage alone: `svg`, `code`, `diagram`.
extension SelfTest {
    private static var appMovedStarted = false

    static func appMovedFlags() -> Bool {
        let defaults = UserDefaults.standard
        guard defaults.bool(forKey: "KiriAppMovedTest") else { return false }
        guard !appMovedStarted else { return true }
        appMovedStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await appMovedStages(stays: defaults.bool(forKey: "KiriAppMovedStay"), only: defaults.string(forKey: "KiriAppMovedStage"))
                reportStayedInTheBackground()
                print("SELFTEST DONE app moved")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    private static func appMovedStages(stays: Bool, only: String?) async {
        let app = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let temporary = [FileManager.default.temporaryDirectory, URL(fileURLWithPath: "/tmp")].map { $0.resolvingSymlinksInPath().path + "/" }
        guard temporary.contains(where: { app.path.hasPrefix($0) }) else {
            return report(false, "the app is a copy in the temporary folder, which the test may move (\(app.path))")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("kiri-app-moved-\(getpid())")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }

        let away = app.deletingLastPathComponent().appendingPathComponent("Moved-\(getpid()).app")
        if !stays {
            do { try FileManager.default.moveItem(at: app, to: away) } catch { return report(false, "the app moves away (\(error))") }
        }
        defer { if !stays { try? FileManager.default.moveItem(at: away, to: app) } }
        print("SELFTEST info the app is \(FileManager.default.fileExists(atPath: app.path) ? "in its place" : "gone from its place")")
        fflush(stdout)

        if only == nil || only == "svg" { await appMovedSVG(folder) }
        if only == nil || only == "code" { await appMovedCode(folder) }
        if only == nil || only == "diagram" { await appMovedDiagram(folder, stays: stays) }
    }

    /// Text typed into an untitled tab, saved as an SVG, and its preview.
    private static func appMovedSVG(_ folder: URL) async {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"30\"><rect width=\"40\" height=\"30\" fill=\"red\"/></svg>\n"
        guard let doc = try? NSDocumentController.shared.openUntitledDocumentAndDisplay(true) as? KiriDocument else {
            return report(false, "an untitled document opens")
        }
        _ = await wait { DocumentWindow.tab(of: doc)?.window != nil }
        guard let tab = DocumentWindow.tab(of: doc) else { return report(false, "an untitled document has a tab") }
        await settle(300)
        tab.container.textView.insertText(svg, replacementRange: NSRange(location: 0, length: 0))
        let url = folder.appendingPathComponent("typed.svg")
        let error: Error? = await withCheckedContinuation { done in
            doc.save(to: url, ofType: doc.fileType ?? "public.plain-text", for: .saveAsOperation) { done.resume(returning: $0) }
        }
        report(error == nil && (try? Data(contentsOf: url)) == Data(svg.utf8), "the typed text is saved as an SVG")
        _ = await wait { tab.previewKind == .svg }
        tab.setTextPreview(true)
        _ = await wait(8) { tab.markdownPreview?.isReady == true }
        let page = await appMovedPage(tab, """
            const picture = document.querySelector('figure.svg-view > img');
            if (picture) { await picture.decode().catch(() => null); }
            return { width: picture ? picture.naturalWidth : 0,
                     styled: getComputedStyle(document.querySelector('figure.svg-view') || document.body).display };
            """)
        report(tab.showsTextPreview && page["width"] as? Int == 40, "its preview shows the picture (\(page))")
    }

    /// The first file of a language with a grammar: colored, by Tree-sitter
    /// or else by the lexer that needs no file.
    private static func appMovedCode(_ folder: URL) async {
        let url = folder.appendingPathComponent("main.py")
        try? Data("def hello():\n    return \"text\"\n".utf8).write(to: url)
        guard let tab = await openLongText("def hello():\n    return \"text\"\n", "main.py", in: folder) else { return report(false, "a Python file opens") }
        let colored = await wait {
            tab.container.textView.textStorage?.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor === SyntaxHighlighter.color(.keyword)
        }
        report(colored, "a Python file has its colors")
    }

    /// A diagram: drawn, or its text where the app's files are gone.
    private static func appMovedDiagram(_ folder: URL, stays: Bool) async {
        guard let tab = await openLongText("# Title\n\n```mermaid\ngraph TD\n  A --> B\n```\n", "diagram.md", in: folder) else {
            return report(false, "a Markdown file opens")
        }
        tab.setTextPreview(true)
        _ = await wait(8) { tab.markdownPreview?.isReady == true }
        await settle(2500)
        let page = await appMovedPage(tab, """
            const source = document.querySelector('figure.mermaid .mermaid-source');
            return { title: document.querySelector('h1')?.textContent || '',
                     drawn: document.querySelectorAll('figure.mermaid.drawn > svg').length,
                     text: !!source && getComputedStyle(source).display !== 'none' };
            """)
        report(page["title"] as? String == "Title" && (stays ? page["drawn"] as? Int == 1 : page["text"] as? Bool == true),
               "a Markdown preview shows its diagram\(stays ? "" : " as text") (\(page))")
    }

    private static func appMovedPage(_ tab: DocumentTab, _ script: String) async -> [String: Any] {
        guard let page = tab.markdownPreview?.webView else { return [:] }
        return (try? await page.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .defaultClient)) as? [String: Any] ?? [:]
    }
}
#endif
