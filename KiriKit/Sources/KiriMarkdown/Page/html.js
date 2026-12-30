// Kiri's script in the preview of an HTML file. It runs in the app's own
// JavaScript world (WKContentWorld.defaultClient), never the page's, and
// changes nothing of the page. It tells the app when the page is there, and
// that something from the internet is held back in it (`remote`). The app
// knows by itself of files outside the folder and of the page's scripts,
// which WebKit leaves out of a page that may not run them (HTMLScripts).
(() => {
  "use strict";
  if (window.kiriHTML) return;
  window.kiriHTML = true;

  const post = (message) => {
    try { window.webkit.messageHandlers.kiri.postMessage(message); } catch (e) { /* not in Kiri */ }
  };
  let told = false;
  const isRemote = (url) => /^(https?|wss?):/i.test(url || "");

  // The page's policy says when it has held something back.
  document.addEventListener("securitypolicyviolation", (e) => {
    if (told || !isRemote(e.blockedURI)) return;
    told = true;
    post({ held: "remote" });
  });

  document.addEventListener("DOMContentLoaded", () => {
    if (window === window.top) post({ ready: true });
  });

  // Called before the page loads again. With `#part` in its address WebKit
  // would go to that part, and not to where the person has scrolled since.
  // (Only for a part that is there: a page can have an address of its own
  // after the `#`.)
  window.kiriStays = () => {
    const part = location.hash.slice(1);
    let name = part;
    try { name = decodeURIComponent(part); } catch (e) { /* as it is written */ }
    if (!name || !(document.getElementById(name) || document.getElementsByName(name).length)) return;
    try { history.replaceState(history.state, "", location.href.split("#")[0]); } catch (e) { /* it goes to the part */ }
  };
})();
