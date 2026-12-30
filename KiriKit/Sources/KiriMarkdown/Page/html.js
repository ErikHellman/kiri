// Kiri's script in the preview of an HTML file. It runs in the app's own
// JavaScript world (WKContentWorld.defaultClient), never the page's, and
// changes nothing of the page. It tells the app when the page is there, and
// what is held back in it: scripts (`scripts`) and what comes from the
// internet (`remote`). The app knows by itself of files outside the folder.
(() => {
  "use strict";
  if (window.kiriHTML) return;
  window.kiriHTML = true;

  const post = (message) => {
    try { window.webkit.messageHandlers.kiri.postMessage(message); } catch (e) { /* not in Kiri */ }
  };
  const told = new Set();
  const held = (what) => {
    if (told.has(what)) return;
    told.add(what);
    post({ held: what });
  };
  const isRemote = (url) => /^(https?|wss?):/i.test(url || "");

  // The page's policy says when it has held something back.
  document.addEventListener("securitypolicyviolation", (e) => {
    if (isRemote(e.blockedURI)) held("remote");
  });

  // A script's type: none, JavaScript's, or a module. Others are data.
  const runs = (script) => {
    const type = (script.getAttribute("type") || "").trim();
    return type === "" || /^module$|(java|ecma)script/i.test(type);
  };

  document.addEventListener("DOMContentLoaded", () => {
    const scripts = Array.from(document.querySelectorAll("script")).filter(runs);
    // Off, a script isn't even asked for, so the policy says nothing of it.
    if (scripts.some((script) => script.src && isRemote(script.src))) held("remote");
    // (`onclick` and the like.)
    const handlers = () => document.evaluate("boolean(//@*[starts-with(name(), 'on')])", document, null,
                                             XPathResult.BOOLEAN_TYPE, null).booleanValue;
    if (scripts.length > 0 || handlers()) held("scripts");
    if (window === window.top) post({ ready: true });
  });
})();
