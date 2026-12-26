import KiriMarkdown
import WebKit

/// The web links in a document that Quick Look draws in a web view. Quick
/// Look opens a clicked link itself, and the main thread waits until the
/// browser has it, which took seconds in reports of hangs. It has no public
/// call to change that. So Kiri listens for clicks in the page, from a
/// script world of its own that the page can't reach, and opens the link
/// without a wait (`DocumentLink`).
///
/// Should a link get past this, Quick Look opens it as before.
final class DocumentLinks: NSObject, WKScriptMessageHandler {
    private static let world = WKContentWorld.world(name: "KiriDocumentLinks")
    private static let name = "kiriLink"
    private weak var web: WKWebView?

    /// Called when Quick Look has made its web view, which loads the page a
    /// moment later: each part of it gets the script as it loads. Called
    /// for each press too, for a page that was there before (one that
    /// asked for its password first): the script reaches it before the
    /// click does.
    func listen(in web: WKWebView) {
        if self.web !== web {
            stop()
            self.web = web
            let content = web.configuration.userContentController
            // (A second one of a name is an error that stops the app.)
            content.removeScriptMessageHandler(forName: Self.name, contentWorld: Self.world)
            content.add(self, contentWorld: Self.world, name: Self.name)
            // Each sheet of a workbook is a frame of another origin, which
            // a script in the page around it can't reach.
            content.addUserScript(WKUserScript(source: Self.script, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        }
        web.evaluateJavaScript(Self.script, in: nil, in: Self.world)
    }

    func stop() {
        web?.configuration.userContentController.removeScriptMessageHandler(forName: Self.name, contentWorld: Self.world)
        web = nil
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let text = message.body as? String, let url = URL(string: text), PreviewLink(url) == .web else { return }
        DocumentLink.open(url, from: web?.window)
    }

    /// Only a real click counts, and only on a link to a web page.
    private static let script = """
        (() => {
          const click = (event) => {
            const link = event.isTrusted && event.button === 0 && event.target.closest && event.target.closest('a[href], area[href]');
            if (!link || !/^https?:$/.test(link.protocol)) return;
            event.preventDefault();
            event.stopPropagation();
            window.webkit.messageHandlers.kiriLink.postMessage(link.href);
          };
          if (document.kiriLinks) return;
          document.kiriLinks = true;
          document.addEventListener('click', click, true);
        })();
        """
}
