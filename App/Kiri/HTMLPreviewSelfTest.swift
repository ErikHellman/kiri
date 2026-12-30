#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import KiriMarkdown
import Network
import WebKit

/// The preview of an HTML file (`HTMLPreview`), with a small site made here
/// and a server on this Mac that stands for the internet: what it is asked
/// for is what would have left the Mac. `-KiriHTMLTest YES` runs these.
extension SelfTest {
    private static var htmlStarted = false

    static func htmlFlags() -> Bool {
        guard UserDefaults.standard.bool(forKey: "KiriHTMLTest") else { return false }
        guard !htmlStarted else { return true }
        htmlStarted = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            Task { @MainActor in
                await htmlStage()
                reportStayedInTheBackground()
                print("SELFTEST DONE html")
                fflush(stdout)
                quit()
            }
        }
        return true
    }

    /// Counts the connections to it, and what each asks for.
    private final class TestServer {
        private let listener: NWListener
        private var open: [NWConnection] = []
        private(set) var connections = 0
        private(set) var paths: [String] = []
        var port: UInt16 { listener.port?.rawValue ?? 0 }

        init?() {
            let parameters = NWParameters.tcp
            // (Only this Mac reaches it, so macOS asks nothing.)
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
            guard let listener = try? NWListener(using: parameters) else { return nil }
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                MainActor.assumeIsolated { self?.take(connection) }
            }
            listener.start(queue: .main)
        }

        func stop() {
            listener.cancel()
            for connection in open { connection.cancel() }
        }

        func forget() {
            connections = 0
            paths = []
        }

        private func take(_ connection: NWConnection) {
            connections += 1
            open.append(connection)
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
                MainActor.assumeIsolated {
                    guard let self, let data else { return }
                    let path = String(decoding: data, as: UTF8.self).split(separator: " ").dropFirst().first.map(String.init) ?? ""
                    self.paths.append(path)
                    let body = path.hasSuffix(".js") ? "document.documentElement.dataset.remote = 'ran';" : ""
                    let answer = "HTTP/1.1 200 OK\r\nContent-Type: text/javascript\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                    connection.send(content: Data(answer.utf8), completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
    }

    private struct TestSite {
        let root: URL
        var folder: URL { root.appendingPathComponent("site") }
        var page: URL { folder.appendingPathComponent("bee garden.html") }

        init?(port: UInt16) {
            let files = FileManager.default
            root = files.temporaryDirectory.appendingPathComponent("kiri-html-\(UUID().uuidString)").resolvingSymlinksInPath()
            guard (try? files.createDirectory(at: folder.appendingPathComponent("img"), withIntermediateDirectories: true)) != nil else { return nil }
            let web = "http://127.0.0.1:\(port)"
            let rows = (1...200).map { "<p id=\"row\($0)\">Row \($0)</p>" }.joined(separator: "\n")
            let html = """
                <!doctype html>
                <html><head><title>Garden</title>
                <link rel="preconnect" href="\(web)">
                <link rel="dns-prefetch" href="\(web)">
                <link rel="stylesheet" href="style.css">
                <link rel="stylesheet" href="../shared.css">
                <link rel="stylesheet" href="\(web)/remote.css">
                <script>document.documentElement.dataset.inline = 'ran'; document.documentElement.dataset.origin = window.origin;</script>
                <script src="local.js"></script>
                <script src="\(web)/remote.js"></script>
                <script type="module" src="module.js"></script>
                </head><body onload="document.documentElement.dataset.handler = 'ran'">
                <h1>Bee garden</h1>
                <img id="near" src="img/near.png"><img id="far" src="\(web)/far.png">
                <iframe id="frame" src="inner.html" width="200" height="60"></iframe>
                <form action="\(web)/form"><button id="send">Send</button></form>
                <a id="web" href="https://example.com/kiri">Web</a>
                <a id="next" href="next.html">Next</a>
                <a id="part" href="#row150">Part</a>
                \(rows)
                </body></html>
                """
            let nunito = Honey.fontURLs.first { $0.lastPathComponent == "Nunito-800.ttf" }.flatMap { try? Data(contentsOf: $0) } ?? Data()
            let all: [(String, Data)] = [
                ("site/bee garden.html", Data(html.utf8)),
                ("site/style.css", Data("""
                    @font-face { font-family: "Site Font"; src: url("site.ttf"); }
                    h1 { color: rgb(1, 2, 3); font-family: "Site Font"; }
                    """.utf8)),
                ("site/site.ttf", nunito),
                ("shared.css", Data("h1 { letter-spacing: 7px; }".utf8)),
                ("site/local.js", Data("document.documentElement.dataset.local = 'ran';".utf8)),
                ("site/module.js", Data("""
                    const root = document.documentElement.dataset;
                    root.module = 'ran';
                    try { root.fetched = await (await fetch('secret.html')).text(); } catch (e) { root.fetched = 'refused'; }
                    try { root.framed = document.getElementById('frame').contentDocument.body.textContent; } catch (e) { root.framed = 'refused'; }
                    """.utf8)),
                ("site/secret.html", Data("secret".utf8)),
                ("site/inner.html", Data("<p>Inner</p><script>document.body.dataset.inner = 'ran'</script>".utf8)),
                ("site/next.html", Data("<p>Next</p>".utf8)),
            ]
            for (name, data) in all where (try? data.write(to: root.appendingPathComponent(name))) == nil { return nil }
            _ = SelfTest.writeImage(to: folder.appendingPathComponent("img/near.png"), type: .png, frames: [.systemRed])
        }
    }

    private static func until(_ seconds: Double = 8, _ isDone: () async -> Bool) async {
        for _ in 0..<Int(seconds * 20) {
            if await isDone() { return }
            await settle(50)
        }
    }

    private static func openHTML(_ url: URL) async -> DocumentTab? {
        let document: KiriDocument? = await withCheckedContinuation { done in
            NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { document, _, _ in
                done.resume(returning: document as? KiriDocument)
            }
        }
        return document.flatMap { DocumentWindow.tab(of: $0) }
    }

    /// What of the page is there, and what of it has run.
    private static func state(_ preview: HTMLPreview) async -> [String: Any] {
        await pageJSON(preview.webView, """
            const h1 = document.querySelector('h1'), root = document.documentElement;
            const near = document.getElementById('near'), frame = document.getElementById('frame');
            await Promise.race([document.fonts.ready, new Promise(r => setTimeout(r, 500))]);
            return { color: h1 ? getComputedStyle(h1).color : '', spacing: h1 ? getComputedStyle(h1).letterSpacing : '',
                     near: near ? near.naturalWidth : 0, font: [...document.fonts].map(f => f.status).join(' '),
                     ran: Object.keys(root.dataset).sort().join(' '), data: Object.assign({}, root.dataset),
                     y: window.scrollY, title: h1 ? h1.textContent : '', href: location.href, zoom: window.innerWidth };
            """) ?? [:]
    }

    /// The names of the page's scripts that have run; nil if the page doesn't answer.
    private static func scriptsRan(_ preview: HTMLPreview) async -> String? { (await state(preview))["ran"] as? String }

    private static func htmlStage() async {
        guard let server = TestServer() else { return report(false, "a server on this Mac for the checks") }
        await until { server.port != 0 }
        guard let site = TestSite(port: server.port) else { return report(false, "a site for the checks") }
        defer {
            server.stop()
            try? FileManager.default.removeItem(at: site.root)
        }
        final class Opened { var urls: [URL] = [] }
        let opened = Opened()
        DocumentLink.openedForTests = { opened.urls.append($0) }
        MarkdownPreview.policyForTests = .ask
        HTMLPreview.forgetAnswersForTests()
        defer {
            DocumentLink.openedForTests = nil
            MarkdownPreview.policyForTests = nil
            HTMLPreview.forgetAnswersForTests()
        }
        let saved = UserDefaults.standard.string(forKey: Prefs.previewExternalKey)
        guard let tab = await openHTML(site.page) else { return report(false, "the HTML file opens") }
        guard let window = tab.window else { return report(false, "the HTML file has a window") }
        FrontEditor.shared.selfTestMain(window)
        report(tab.previewKind == .html && !tab.showsTextPreview && tab.textPreview == nil, "an HTML file opens as text, and makes no preview")

        tab.setTextPreview(true)
        await until { tab.textPreview?.isReady == true && tab.textPreview?.view.superview === window.slot(for: tab) }
        guard let preview = tab.textPreview as? HTMLPreview else { return report(false, "an HTML file has an HTML preview") }
        await heldBackStage(tab, preview, server)
        await linksStage(tab, preview, opened: { opened.urls })
        await acceptedStage(tab, preview, server)
        await besideStage(tab, preview)
        await stuckStage(tab, preview)
        await settingStage(site, server)
        report(UserDefaults.standard.string(forKey: Prefs.previewExternalKey) == saved, "the saved setting is as it was")
    }

    /// Nothing runs and nothing goes out, and the page has its folder.
    private static func heldBackStage(_ tab: DocumentTab, _ preview: HTMLPreview, _ server: TestServer) async {
        await until { (await state(preview))["near"] as? Int ?? 0 > 0 }
        await until(4) { tab.previewNotice?.scripts == true && tab.previewNotice?.remote == true && tab.previewNotice?.outside == true }
        // (Time for what would go out late.)
        await settle(1500)
        let shown = await state(preview)
        report(shown["color"] as? String == "rgb(1, 2, 3)", "the page has the stylesheet of its folder (\(shown["color"] ?? "-"))")
        report(shown["near"] as? Int ?? 0 > 0, "and the picture in a folder under it (\(shown["near"] ?? "-"))")
        report(shown["font"] as? String == "loaded", "and the font (\(shown["font"] ?? "-"))")
        report(shown["spacing"] as? String == "normal", "a stylesheet outside the folder waits (\(shown["spacing"] ?? "-"))")
        report((shown["ran"] as? String)?.isEmpty == true, "no script of the page runs (ran: \(shown["ran"] ?? "-"))")
        report(server.connections == 0, "nothing connects to the internet, not even a preconnect (\(server.connections), \(server.paths))")
        report(tab.previewNotice == PreviewHeldBack(remote: true, outside: true, scripts: true, isPage: true),
               "the notice says what waits (\(tab.previewNotice?.notice ?? "none"))")
        // White under a page without a background, in every theme.
        let image: NSImage? = await withCheckedContinuation { done in
            preview.webView.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
        }
        let bitmap = image?.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:))
        let corner = bitmap?.colorAt(x: (bitmap?.pixelsWide ?? 0) - 40, y: 4)?.usingColorSpace(.deviceRGB)
        report((corner?.whiteness ?? 0) > 0.98, "the page is on white, as in a browser (\(String(describing: corner)))")
    }

    private static func linksStage(_ tab: DocumentTab, _ preview: HTMLPreview, opened: () -> [URL]) async {
        let before = await state(preview)
        func click(_ id: String) async { _ = await pageJSON(preview.webView, "document.getElementById('\(id)').click(); return {};") }
        await click("web")
        await until(2) { opened().count == 1 }
        await click("next")
        await until(2) { opened().count == 2 }
        report(opened().first?.absoluteString == "https://example.com/kiri", "a web link goes to the browser (\(opened()))")
        report(opened().last.flatMap(MarkdownPage.fileURL(for:))?.lastPathComponent == "next.html", "a link to another page of the folder opens that file")
        await click("send")
        await click("part")
        await settle(300)
        let after = await state(preview)
        report((after["y"] as? Double ?? 0) > 500, "a link to a part of the page goes there (\(after["y"] ?? "-"))")
        report((after["href"] as? String)?.hasPrefix(before["href"] as? String ?? "?") == true && opened().count == 2, "the page stays the page, also after a form")

        // View ▸ Open in Browser.
        guard let main = NSApp.mainMenu else { return report(false, "a menu bar") }
        updateMenu(main)
        let item = main.items.compactMap(\.submenu).flatMap(\.items).first { $0.title == KiriCommands.openInBrowserTitle }
        if let item, item.isEnabled, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        await until(2) { opened().count == 3 }
        report(opened().last?.path == tab.document.location?.path, "Open in Browser opens the file (\(opened().last?.path ?? "-"))")
    }

    /// Accepted, it is a page as in a browser, but it reads no other file.
    private static func acceptedStage(_ tab: DocumentTab, _ preview: HTMLPreview, _ server: TestServer) async {
        server.forget()
        tab.answerPreviewNotice(accept: true)
        await until { ((await state(preview))["data"] as? [String: String])?["framed"] != nil }
        let shown = await state(preview)
        let data = shown["data"] as? [String: String] ?? [:]
        report(["inline", "local", "remote", "module", "handler"].allSatisfy { data[$0] == "ran" }, "Accept runs the scripts, also modules (\(data))")
        report(shown["spacing"] as? String == "7px", "and loads files outside the folder (\(shown["spacing"] ?? "-"))")
        report(server.paths.contains("/far.png") && server.paths.contains("/remote.js"), "and what is on the internet (\(server.paths))")
        report(tab.previewNotice == nil, "and the notice goes")
        report(data["origin"] == "null" && data["fetched"] == "refused" && data["framed"] == "refused",
               "a script can't read another file of the folder (\(data["origin"] ?? "-"), \(data["fetched"] ?? "-"), \(data["framed"] ?? "-"))")
    }

    /// Beside the text it follows the typing, in its place.
    private static func besideStage(_ tab: DocumentTab, _ preview: HTMLPreview) async {
        tab.setTextPreview(false)
        let top = tab.controller.currentPosition()?.topLine
        report(tab.window?.tabs.togglePreviewBeside(source: .menu) == true, "the page shows beside its text")
        await until { preview.view.superview != nil && preview.isReady }
        await settle(800)
        report(tab.controller.currentPosition()?.topLine == top, "the text stays where it was")
        // (Scrolled on after a link to a part, which stays in the address.)
        _ = await pageJSON(preview.webView, "document.getElementById('part').click(); window.scrollTo(0, 1200); return {};")
        await settle(200)
        let before = (await state(preview))["y"] as? Double ?? 0
        guard let text = tab.controller.textView else { return report(false, "the text beside the page") }
        for word in ["A", " new", " bee"] {
            let at = (text.string as NSString).range(of: "</h1>").location
            text.insertText(word, replacementRange: NSRange(location: at, length: 0))
            await settle(190)
        }
        await until { (await state(preview))["title"] as? String == "Bee gardenA new bee" }
        await settle(400)
        let after = await state(preview)
        report(after["title"] as? String == "Bee gardenA new bee" && tab.document.isDocumentEdited, "the page follows the text, before it is saved (\(after["title"] ?? "-"))")
        report(before > 1000 && abs((after["y"] as? Double ?? 0) - before) < 2, "and keeps its place (\(before), \(after["y"] ?? "-"))")
    }

    /// A script that never ends doesn't keep the page from the next change.
    private static func stuckStage(_ tab: DocumentTab, _ preview: HTMLPreview) async {
        guard let text = tab.controller.textView else { return }
        let old = preview.webView
        let at = (text.string as NSString).range(of: "</body>").location
        text.insertText("<script>while (true) {}</script>", replacementRange: NSRange(location: at, length: 0))
        await settle(2500)
        text.undoManager?.undo()
        let undone = ContinuousClock.now
        await until(20) { preview.webView !== old && preview.webView.superview === preview.view }
        await until { (await state(preview))["title"] as? String == "Bee gardenA new bee" }
        report((await state(preview))["title"] as? String == "Bee gardenA new bee" && preview.webView !== old,
               "after an endless script is gone, the page shows again (after \(ContinuousClock.now - undone))")
        text.undoManager?.removeAllActions()
        tab.document.updateChangeCount(.changeCleared)
        tab.document.close()
    }

    /// Deny, Always Deny and Always Allow.
    private static func settingStage(_ site: TestSite, _ server: TestServer) async {
        func preview(_ policy: PreviewExternalContent) async -> (DocumentTab, HTMLPreview)? {
            MarkdownPreview.policyForTests = policy
            guard let tab = await openHTML(site.page) else { return nil }
            tab.setTextPreview(true)
            await until { tab.textPreview?.isReady == true }
            await settle(1000)
            return (tab.textPreview as? HTMLPreview).map { (tab, $0) }
        }
        HTMLPreview.forgetAnswersForTests()
        server.forget()
        guard let (tab, page) = await preview(.ask) else { return report(false, "the file opens again") }
        report(tab.previewNotice?.scripts == true, "after a new launch the notice asks again")
        tab.answerPreviewNotice(accept: false)
        await settle(500)
        var ran = await scriptsRan(page)
        report(tab.previewNotice == nil && ran?.isEmpty == true, "Deny takes the notice away, and nothing runs")
        tab.document.close()
        HTMLPreview.forgetAnswersForTests()
        guard let (denied, deniedPage) = await preview(.deny) else { return report(false, "the file opens again") }
        ran = await scriptsRan(deniedPage)
        report(denied.previewNotice == nil && ran?.isEmpty == true, "Always Deny shows no notice, and nothing runs")
        denied.document.close()
        guard let (allowed, allowedPage) = await preview(.allow) else { return report(false, "the file opens again") }
        ran = await scriptsRan(allowedPage)
        report(allowed.previewNotice?.scripts == true && ran?.isEmpty == true,
               "Always Allow is about pictures: scripts still wait for the person")
        report(server.connections == 0, "and nothing connects (\(server.connections))")
        allowed.document.close()
    }
}

private extension NSColor {
    var whiteness: CGFloat { min(redComponent, greenComponent, blueComponent) }
}
#endif
