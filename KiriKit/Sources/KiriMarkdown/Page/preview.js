// Kiri's Markdown preview page script. It runs in the app's own JavaScript
// world (WKContentWorld.defaultClient), never the page's: the page itself
// runs no scripts. The app calls `kiriPreview.update` with each rendering
// (MarkdownHTML) and posts to `kiri` for what only it can do (copying).
(() => {
  "use strict";
  if (window.kiriPreview) return;

  const post = (message) => {
    try { window.webkit.messageHandlers.kiri.postMessage(message); } catch (e) { /* not in Kiri */ }
  };

  /** The blocks that say which line of the file they start on, in page order. */
  const blocks = () => Array.from(document.querySelectorAll("[data-line]"));

  /** The line of the block at the top of the window. */
  const topLine = () => {
    if (window.scrollY < 4) return 1;
    let best = 1;
    for (const el of blocks()) {
      const r = el.getBoundingClientRect();
      if (r.height === 0) continue;
      // (`scrollToLine` leaves its block 12 px below the top: that one counts.)
      if (r.top <= 16) best = Number(el.dataset.line) || best;
      else break;
    }
    return best;
  };

  /** The place of the text that the page was last asked to show (Sync Scrolling). */
  let followed = null;

  /** Where `jump` left the page: a scroll event there isn't the reader's. */
  let jumpedTo = null;
  /** Scrolls the page from here, not by the reader's hand. */
  const jump = (y) => {
    window.scrollTo(0, y);
    jumpedTo = window.scrollY;
  };

  /** Scrolls the block that has `line` to the top; returns that block's line. */
  const scrollToLine = (line) => {
    // (From here on the page is at this line, not where the text was.)
    followed = null;
    if (line <= 1) { jump(0); return 1; }
    let target = null;
    for (const el of blocks()) {
      const l = Number(el.dataset.line);
      if (l <= line) target = el; else break;
    }
    if (!target) { jump(0); return 1; }
    const y = target.getBoundingClientRect().top + window.scrollY - 12;
    jump(Math.max(0, y));
    return topLine();
  };

  // MARK: Sync Scrolling

  // Beside its text the page follows the text's scrolling (`follow`), and
  // tells the app when the reader scrolls it, so that the text follows.
  // Both go by a place: the line at the top, with how far into it, and how
  // many screens the end is away (`ScrollPlace` has the same arithmetic).

  /** The text has been followed: the page tells where it is scrolled to. */
  let syncing = false;
  /** The reader scrolled the page last, not the text. */
  let leads = false;
  /** How many lines the text has. */
  let lineCount = 0;
  /** Where lines are on the page, both rising: `[{line, y}]`; null when to be measured. */
  let marks = null;

  const pageMarks = () => {
    if (marks) return marks;
    const list = [{ line: 1, y: 0 }];
    const add = (line, y) => {
      const last = list[list.length - 1];
      if (line > last.line && y > last.y) list.push({ line, y });
    };
    for (const el of blocks()) {
      const r = el.getBoundingClientRect();
      // (12 px below the top, as `scrollToLine` leaves a block.)
      if (r.height > 0) add(Number(el.dataset.line), r.top + window.scrollY - 12);
    }
    add(lineCount + 1, document.getElementById("kiri-page").getBoundingClientRect().bottom + window.scrollY - 12);
    marks = list;
    return list;
  };

  /** `value` on the scale `from`, put on the scale `to`, between the two marks around it. */
  const between = (value, from, to) => {
    const list = pageMarks();
    let low = 0, high = list.length - 1;
    while (low < high) {
      const middle = (low + high + 1) >> 1;
      if (list[middle][from] <= value) low = middle; else high = middle - 1;
    }
    const a = list[low], b = list[low + 1];
    if (!b) return a[to];
    return a[to] + (b[to] - a[to]) * Math.max(0, value - a[from]) / (b[from] - a[from]);
  };

  /** The most the page scrolls. */
  const pageEnd = () => Math.max(0, document.documentElement.scrollHeight - window.innerHeight);

  const placeNow = () => {
    const end = pageEnd();
    const y = Math.min(Math.max(window.scrollY, 0), end);
    const screen = Math.min(window.innerHeight, end);
    return { line: between(y, "y", "line"), rest: screen > 0 ? Math.min((end - y) / screen, 1) : 1 };
  };

  const goTo = (place) => {
    const end = pageEnd();
    jump(end - place.rest * (end - Math.min(between(place.line, "line", "y"), end)));
  };

  // A picture that loads, a section that opens or another width moves the
  // blocks: the page stays at the text's place.
  const size = () => [document.documentElement.scrollHeight, window.innerWidth, window.innerHeight].join(" ");
  let sizeThen = "";
  const settle = () => {
    marks = null;
    sizeThen = size();
    if (syncing && !leads && followed) goTo(followed);
  };
  new ResizeObserver(settle).observe(document.getElementById("kiri-page"));

  // Where the reader is, told to the app once scrolling settles, so
  // switching back to the text shows the same place; beside the text, at
  // each step too.
  let scrollTimer = 0;
  window.addEventListener("scroll", () => {
    clearTimeout(scrollTimer);
    scrollTimer = setTimeout(() => post({ top: topLine() }), 120);
    if (!syncing || (jumpedTo !== null && Math.abs(window.scrollY - jumpedTo) < 1)) return;
    // (Moved by a change of size, not by the reader.)
    if (!leads && size() !== sizeThen) return settle();
    jumpedTo = null;
    leads = true;
    post({ place: placeNow() });
  }, { passive: true });

  const addCopyButtons = (root) => {
    for (const block of root.querySelectorAll(".code")) {
      if (block.querySelector(".copy")) continue;
      const button = document.createElement("button");
      button.className = "copy";
      button.type = "button";
      button.textContent = "Copy";
      button.setAttribute("aria-label", "Copy code");
      button.addEventListener("click", () => {
        post({ copy: block.querySelector("code").textContent });
        button.textContent = "Copied";
        button.classList.add("done");
        setTimeout(() => { button.textContent = "Copy"; button.classList.remove("done"); }, 1500);
      });
      block.appendChild(button);
    }
  };

  /**
   * The message of an HTML mail (`MailPage`), which has styles of its own:
   * in a shadow tree they reach nothing else on the page. The app has
   * cleaned it, and the page's policy holds in there too.
   */
  const openMails = (root) => {
    for (const el of root.querySelectorAll(".mail-html[data-html]")) {
      el.attachShadow({ mode: "open" }).innerHTML = el.dataset.html;
      el.removeAttribute("data-html");
    }
  };

  // MARK: Task lists

  // A task's box ticks and unticks on a click, Space or Return. Only the
  // page changes, never the file. A new rendering of the same document
  // (typing beside the preview) keeps what was ticked here: each task is
  // known by how the file had it, its own text (not its subtasks') and
  // which of the tasks with that text it is.
  const flipped = new Set();
  const taskKeys = new WeakMap();

  const ownText = (li) => Array.from(li.childNodes)
    .filter((n) => !(n.nodeType === 1 && (n.tagName === "UL" || n.tagName === "OL")))
    .map((n) => n.textContent).join("").replace(/\s+/g, " ").trim();

  const setTask = (li, done) => {
    li.classList.toggle("done", done);
    li.querySelector(":scope > .check")?.setAttribute("aria-checked", String(done));
  };

  /** Names the page's tasks and ticks again the ones ticked here before. */
  const restoreTasks = (root) => {
    const seen = new Map();
    for (const li of root.querySelectorAll("li.task")) {
      const base = (li.classList.contains("done") ? "x" : " ") + ownText(li);
      const n = (seen.get(base) || 0) + 1;
      seen.set(base, n);
      const key = base + "\u0000" + n;
      taskKeys.set(li, key);
      if (flipped.has(key)) setTask(li, !li.classList.contains("done"));
    }
  };

  const toggleTask = (check) => {
    const li = check.parentElement;
    if (!li || !li.classList.contains("task")) return;
    setTask(li, !li.classList.contains("done"));
    li.classList.add("ticked");
    const key = taskKeys.get(li);
    if (key === undefined) return;
    if (flipped.has(key)) flipped.delete(key); else flipped.add(key);
  };

  const checkAt = (target) => (target instanceof Element ? target.closest("li.task > .check") : null);

  document.addEventListener("click", (e) => {
    const check = checkAt(e.target);
    if (check) toggleTask(check);
  });
  document.addEventListener("keydown", (e) => {
    if (e.key !== " " && e.key !== "Enter") return;
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const check = checkAt(e.target);
    if (!check) return;
    e.preventDefault();
    toggleTask(check);
  });

  // MARK: Mermaid

  const css = (name) => getComputedStyle(document.documentElement).getPropertyValue(name).trim();

  const isDark = () => getComputedStyle(document.documentElement).colorScheme === "dark";

  /** A token of the theme as it is on paper (the print rule of `MarkdownPage.Style`). */
  const paperCSS = (name) => {
    for (const rule of document.getElementById("kiri-style").sheet.cssRules) {
      if (rule.media?.mediaText === "print") return rule.cssRules[0].style.getPropertyValue(name).trim();
    }
    return css(name);
  };

  /** Mermaid in Honey: the theme's tokens and the page's font (read with `css`) as its theme variables. */
  const mermaidConfig = (css, dark) => {
    const v = {
      darkMode: dark,
      background: "transparent",
      fontFamily: css("--text-font"),
      fontSize: "14px",
      primaryColor: css("--surface-2"),
      primaryTextColor: css("--fg"),
      primaryBorderColor: css("--accent"),
      secondaryColor: css("--accent-soft"),
      secondaryTextColor: css("--fg"),
      secondaryBorderColor: css("--line"),
      tertiaryColor: css("--surface-3"),
      tertiaryTextColor: css("--fg"),
      tertiaryBorderColor: css("--line"),
      lineColor: css("--fg-muted"),
      textColor: css("--fg"),
      mainBkg: css("--surface-2"),
      nodeBorder: css("--accent"),
      clusterBkg: css("--surface"),
      clusterBorder: css("--line"),
      titleColor: css("--fg"),
      edgeLabelBackground: css("--surface"),
      noteBkgColor: css("--accent-soft"),
      noteTextColor: css("--fg"),
      noteBorderColor: css("--accent"),
      actorBkg: css("--surface-2"),
      actorBorder: css("--accent"),
      actorTextColor: css("--fg"),
      actorLineColor: css("--fg-muted"),
      signalColor: css("--fg"),
      signalTextColor: css("--fg"),
      labelBoxBkgColor: css("--surface-2"),
      labelBoxBorderColor: css("--accent"),
      labelTextColor: css("--fg"),
      loopTextColor: css("--fg"),
      activationBkgColor: css("--accent-soft"),
      activationBorderColor: css("--accent"),
      sequenceNumberColor: css("--accent-fg"),
      errorBkgColor: css("--surface-2"),
      errorTextColor: css("--danger"),
      git0: css("--accent"), git1: css("--syn-function"), git2: css("--syn-keyword"), git3: css("--syn-string"),
      git4: css("--syn-type"), git5: css("--syn-property"), git6: css("--syn-number"), git7: css("--syn-tag"),
      pie1: css("--accent"), pie2: css("--syn-function"), pie3: css("--syn-keyword"), pie4: css("--syn-string"),
      pie5: css("--syn-type"), pie6: css("--syn-property"), pie7: css("--syn-number"), pie8: css("--syn-tag"),
      pieTitleTextColor: css("--fg"), pieSectionTextColor: css("--accent-fg"), pieLegendTextColor: css("--fg"),
      pieStrokeColor: css("--surface"), pieOuterStrokeColor: css("--line"),
    };
    return { startOnLoad: false, securityLevel: "strict", theme: "base", themeVariables: v, darkMode: dark,
             fontFamily: v.fontFamily, sequence: { mirrorActors: false } };
  };

  // What DOMPurify keeps of a drawing: what Mermaid itself keeps in strict
  // mode (labels are HTML in a foreignObject), returned as a fragment.
  const purifyConfig = { ADD_TAGS: ["foreignobject"], ADD_ATTR: ["dominant-baseline"],
                         HTML_INTEGRATION_POINTS: { foreignobject: true }, RETURN_DOM_FRAGMENT: true };

  let drawn = 0;
  /** The drawing of a diagram, with the id `id`. */
  const drawing = async (source, id) => {
    const { svg } = await window.mermaid.render(id, source.textContent);
    // Mermaid's drawing is markup made from the file's text, so it goes
    // through DOMPurify (with Mermaid's own settings) and comes back as
    // nodes, never straight into the page as HTML.
    return DOMPurify.sanitize(svg, purifyConfig);
  };

  const drawMermaid = async () => {
    const figures = Array.from(document.querySelectorAll("figure.mermaid"));
    if (!figures.length) return true;
    if (!window.mermaid || !window.DOMPurify) return false;
    try { await document.fonts.ready; } catch (e) { /* draw anyway */ }
    window.mermaid.initialize(mermaidConfig(css, isDark()));
    for (const figure of figures) {
      const source = figure.querySelector(".mermaid-source");
      if (!source) continue;
      const id = "kiri-mermaid-" + (++drawn);
      try {
        const svg = await drawing(source, id);
        for (const old of figure.querySelectorAll("svg, .mermaid-error, .mermaid-paper")) old.remove();
        figure.prepend(svg);
        figure.classList.add("drawn");
        figure.classList.remove("failed");
      } catch (e) {
        document.getElementById(id)?.remove();
        document.getElementById("d" + id)?.remove();
        for (const old of figure.querySelectorAll("svg, .mermaid-error, .mermaid-paper")) old.remove();
        const error = document.createElement("p");
        error.className = "mermaid-error";
        error.textContent = "This diagram has a mistake: " + String((e && e.message) || e).split("\n")[0];
        figure.insertBefore(error, source);
        figure.classList.add("failed");
        figure.classList.remove("drawn");
      }
    }
    return true;
  };

  // MARK: Printing

  // The page prints as it is, with the print rules of its styles. Two things
  // a style can't do. The diagrams of a dark theme can't change their colors:
  // each gets a second drawing in the light colors, which shows on paper only.
  // And a table breaks its lines between words, but one that is too wide even
  // so has to break them anywhere, or its last columns are not on the paper.

  /** A sheet of A4 or Letter inside its margins, as WebKit prints on it. */
  const paperWidth = 600;

  const fitTables = () => {
    const scale = parseFloat(css("--scale")) || 1;
    for (const box of document.querySelectorAll(".table")) {
      const width = box.style.width;
      box.style.width = "0";
      box.classList.toggle("tight", (box.querySelector("table")?.offsetWidth ?? 0) / scale > paperWidth);
      box.style.width = width;
    }
  };

  const removePaperDrawings = () => {
    for (const old of document.querySelectorAll(".mermaid-paper")) old.remove();
  };

  const drawForPaper = async () => {
    removePaperDrawings();
    if (!isDark() || !window.mermaid || !window.DOMPurify) return;
    const figures = document.querySelectorAll("figure.mermaid.drawn");
    if (!figures.length) return;
    window.mermaid.initialize(mermaidConfig(paperCSS, false));
    for (const figure of figures) {
      const source = figure.querySelector(".mermaid-source");
      const id = "kiri-mermaid-" + (++drawn);
      try {
        const paper = document.createElement("div");
        paper.className = "mermaid-paper";
        paper.append(await drawing(source, id));
        figure.append(paper);
      } catch (e) {
        // (It prints as it shows.)
        document.getElementById(id)?.remove();
        document.getElementById("d" + id)?.remove();
      }
    }
    window.mermaid.initialize(mermaidConfig(css, true));
  };

  // MARK: Zooming diagrams and pictures

  // A Mermaid diagram, or an SVG file's picture, zooms and moves by itself,
  // the page around it as it is: a pinch or a scroll with ⌘ held over it
  // (the app sends those, `zoomAt`), the + − and percent buttons that show
  // on hover, and +, −, 0 and the arrows while it has the keyboard. Once
  // zoomed, a drag or a scroll moves it around, and a double-click (or
  // the percent, or 0) puts it back. A new rendering of the same document
  // keeps each diagram's zoom.
  const zoomableSelector = "figure.mermaid.drawn, figure.svg-view";
  const zooms = new Map();
  const reducedMotion = () => window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const clamp = (v, lo, hi) => Math.min(hi, Math.max(lo, v));

  const isPicture = (figure) => figure.classList.contains("svg-view");
  const limits = (figure) => (isPicture(figure) ? { min: 0.1, max: 32 } : { min: 0.5, max: 10 });
  const drawingOf = (figure) => figure.querySelector(":scope > svg, :scope > img");
  const zoomableAt = (el) => (el instanceof Element ? el.closest(zoomableSelector) : null);

  /** What a figure's zoom is kept by: which diagram it is, and its source. */
  const keyOf = (figure) => {
    if (isPicture(figure)) return "picture";
    const all = Array.from(document.querySelectorAll("figure.mermaid"));
    return all.indexOf(figure) + "\u0000" + (figure.querySelector(".mermaid-source")?.textContent || "");
  };
  const zoomOf = (figure) => zooms.get(keyOf(figure)) || { s: 1, x: 0, y: 0 };

  /** The drawing's box as laid out (before its zoom), in the window. */
  const laidOut = (figure, drawing, z) => {
    const r = drawing.getBoundingClientRect();
    return { left: r.left - z.x, top: r.top - z.y, width: r.width / z.s, height: r.height / z.s };
  };

  /**
   * Keeps the drawing where it can be seen: at its size or smaller it
   * stays in the middle of where it was laid out; larger, it can't leave
   * a gap at a side of the figure that it could fill.
   */
  const placed = (figure, drawing, z) => {
    const was = zoomOf(figure);
    const box = laidOut(figure, drawing, was);
    if (z.s <= 1.0005) {
      return { s: z.s, x: (box.width - box.width * z.s) / 2, y: (box.height - box.height * z.s) / 2 };
    }
    const c = figure.getBoundingClientRect();
    const axis = (start, size, from, room, offset) => {
      const lo = Math.min(from, from + room - size), hi = Math.max(from, from + room - size);
      return clamp(start + offset, lo, hi) - start;
    };
    return {
      s: z.s,
      x: axis(box.left, box.width * z.s, c.left, c.width, z.x),
      y: axis(box.top, box.height * z.s, c.top, c.height, z.y),
    };
  };

  const setZoom = (figure, z, animate) => {
    const drawing = drawingOf(figure);
    if (!drawing) return;
    const zoomed = Math.abs(z.s - 1) > 0.001;
    const key = keyOf(figure);
    if (zoomed) zooms.set(key, z); else zooms.delete(key);
    figure.classList.toggle("animate", Boolean(animate) && !reducedMotion());
    figure.classList.toggle("zoomed", zoomed);
    drawing.style.transform = zoomed ? `translate(${z.x}px, ${z.y}px) scale(${z.s})` : "";
    const percent = figure.querySelector(":scope > .zoom-controls .zoom-reset");
    if (percent) percent.textContent = Math.round(z.s * 100) + "%";
  };

  /** Zooms `figure` by `factor`, keeping the point (cx, cy) of the window where it is. */
  const zoomAround = (figure, factor, cx, cy, animate) => {
    const drawing = drawingOf(figure);
    if (!drawing) return;
    const z = zoomOf(figure);
    const { min, max } = limits(figure);
    const s = clamp(z.s * factor, min, max);
    if (Math.abs(s - z.s) < 0.0001) return;
    const box = laidOut(figure, drawing, z);
    const ux = (cx - box.left - z.x) / z.s, uy = (cy - box.top - z.y) / z.s;
    setZoom(figure, placed(figure, drawing, { s, x: cx - box.left - ux * s, y: cy - box.top - uy * s }), animate);
  };

  /** The middle of the part of `figure` in the window. */
  const middle = (figure) => {
    const r = figure.getBoundingClientRect();
    const top = Math.max(r.top, 0), bottom = Math.min(r.bottom, window.innerHeight);
    return { x: r.left + r.width / 2, y: bottom > top ? (top + bottom) / 2 : r.top + r.height / 2 };
  };

  /** A step bigger (1), smaller (-1), or back to its size (0). */
  const stepZoom = (figure, step) => {
    if (step === 0) {
      setZoom(figure, { s: 1, x: 0, y: 0 }, true);
      return;
    }
    const m = middle(figure);
    zoomAround(figure, step > 0 ? 1.25 : 0.8, m.x, m.y, true);
  };

  /** Moves a zoomed figure's drawing by (dx, dy); false when it isn't zoomed. */
  const pan = (figure, dx, dy) => {
    const z = zoomOf(figure);
    const drawing = drawingOf(figure);
    if (z.s <= 1.001 || !drawing) return false;
    setZoom(figure, placed(figure, drawing, { s: z.s, x: z.x + dx, y: z.y + dy }), false);
    return true;
  };

  const button = (cls, text, label, step) => {
    const b = document.createElement("button");
    b.type = "button";
    b.className = cls;
    b.textContent = text;
    b.setAttribute("aria-label", label);
    b.addEventListener("click", (e) => {
      e.stopPropagation();
      const figure = zoomableAt(b);
      if (figure) stepZoom(figure, step);
    });
    return b;
  };

  /** Makes the page's diagrams (and an SVG's picture) zoomable, at the zoom each had. */
  const prepareZoomables = (root) => {
    for (const figure of root.querySelectorAll("figure.mermaid, figure.svg-view")) {
      const can = figure.matches(zoomableSelector) && drawingOf(figure) !== null;
      figure.classList.toggle("zoomable", can);
      let controls = figure.querySelector(":scope > .zoom-controls");
      if (!can) {
        controls?.remove();
        figure.removeAttribute("tabindex");
        continue;
      }
      const what = isPicture(figure) ? "Picture" : "Diagram";
      figure.tabIndex = 0;
      figure.setAttribute("role", "group");
      figure.setAttribute("aria-label", what + ": pinch, or press + and −, to zoom; 0 to reset");
      if (!controls) {
        controls = document.createElement("div");
        controls.className = "zoom-controls";
        controls.setAttribute("role", "toolbar");
        controls.setAttribute("aria-label", what + " zoom");
        controls.append(button("zoom-out", "−", "Zoom out", -1),
                        button("zoom-reset", "100%", "Actual size", 0),
                        button("zoom-in", "+", "Zoom in", 1));
        figure.appendChild(controls);
      }
      const z = zooms.get(keyOf(figure));
      if (z) setZoom(figure, z, false);
    }
  };

  // A pinch or a ⌘-scroll from the app: the figure under the pointer
  // when the gesture began keeps it to the end.
  let gesture = null;
  let liveTimer = 0;
  const zoomAt = (x, y, amount, began) => {
    if (began || gesture === null) {
      let figure = zoomableAt(document.elementFromPoint(x, y));
      // An SVG file's picture is the whole page.
      if (!figure) figure = document.querySelector("figure.svg-view.zoomable");
      gesture = { figure };
    }
    const figure = gesture.figure;
    if (!figure || !figure.isConnected) return { figure: false };
    figure.classList.add("live");
    clearTimeout(liveTimer);
    liveTimer = setTimeout(() => figure.classList.remove("live"), 200);
    zoomAround(figure, Math.max(0.05, 1 + amount), x, y, false);
    return { figure: true, scale: zoomOf(figure).s };
  };

  // A scroll (without ⌘) over a zoomed figure moves its drawing.
  document.addEventListener("wheel", (e) => {
    if (e.metaKey || e.ctrlKey) return;
    const figure = zoomableAt(e.target);
    if (!figure) return;
    const unit = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? window.innerHeight : 1;
    if (pan(figure, -e.deltaX * unit, -e.deltaY * unit)) e.preventDefault();
  }, { passive: false });

  // A drag moves it, once zoomed.
  let drag = null;
  document.addEventListener("pointerdown", (e) => {
    if (e.button !== 0 || (e.target instanceof Element && e.target.closest(".zoom-controls"))) return;
    const figure = zoomableAt(e.target);
    if (!figure || !figure.classList.contains("zoomed")) return;
    e.preventDefault();
    figure.focus({ preventScroll: true });
    drag = { figure, x: e.clientX, y: e.clientY, id: e.pointerId };
    figure.setPointerCapture(e.pointerId);
    figure.classList.add("dragging");
  });
  document.addEventListener("pointermove", (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    pan(drag.figure, e.clientX - drag.x, e.clientY - drag.y);
    drag.x = e.clientX;
    drag.y = e.clientY;
  });
  const endDrag = (e) => {
    if (!drag || e.pointerId !== drag.id) return;
    drag.figure.classList.remove("dragging");
    drag = null;
  };
  document.addEventListener("pointerup", endDrag);
  document.addEventListener("pointercancel", endDrag);

  // A double-click puts a zoomed figure back.
  document.addEventListener("dblclick", (e) => {
    if (e.target instanceof Element && e.target.closest(".zoom-controls")) return;
    const figure = zoomableAt(e.target);
    if (!figure || !figure.classList.contains("zoomed")) return;
    e.preventDefault();
    window.getSelection()?.removeAllRanges();
    stepZoom(figure, 0);
  });

  // The keyboard, on a figure that has it: + and − zoom, 0 puts it back,
  // the arrows move a zoomed one (and scroll the page otherwise).
  document.addEventListener("keydown", (e) => {
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    const figure = e.target instanceof Element && e.target.matches(".zoomable") ? e.target : null;
    if (!figure) return;
    const arrows = { ArrowLeft: [40, 0], ArrowRight: [-40, 0], ArrowUp: [0, 40], ArrowDown: [0, -40] };
    if (e.key === "+" || e.key === "=") stepZoom(figure, 1);
    else if (e.key === "-" || e.key === "_") stepZoom(figure, -1);
    else if (e.key === "0") stepZoom(figure, 0);
    else if (arrows[e.key] && pan(figure, arrows[e.key][0], arrows[e.key][1])) { /* moved */ }
    else return;
    e.preventDefault();
  });

  // MARK: To the text

  // A double-click on a word tells the app which one it is, and the app goes
  // to it in the text. The page doesn't know where a word is in the file,
  // only the line of its block: with it go the word, and how many times the
  // same word stands before it in the block (`MarkdownHTML.place`).

  /** What a double-click means something else on, or nothing. */
  const notWords = "a, button, summary, figure, img, video, audio, .check";

  /** The words of a text: `PageWords` cuts it in the same way. */
  const words = /[\p{L}\p{M}\p{N}_]+|[^\p{L}\p{M}\p{N}_\p{White_Space}]+/gu;

  /** The text in `root`, and where each of its text nodes starts in it. */
  const textIn = (root) => {
    let text = "";
    const nodes = [];
    const tree = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT, (n) =>
      (n.nodeType === 1 && n.matches(".copy") ? NodeFilter.FILTER_REJECT : NodeFilter.FILTER_ACCEPT));
    while (tree.nextNode()) {
      const node = tree.currentNode;
      if (node.nodeType === 3) {
        nodes.push({ node, start: text.length });
        text += node.data;
      } else if (node.tagName === "BR" || node.tagName === "IMG") {
        text += "\n";
      }
    }
    return { text, nodes };
  };

  /** The word of `root` at (x, y) in the window, and how many of it are before it. */
  const wordAt = (root, x, y) => {
    const caret = document.caretRangeFromPoint(x, y);
    const { text, nodes } = textIn(root);
    const at = nodes.find((n) => n.node === caret?.startContainer);
    if (!at) return null;
    const place = at.start + caret.startOffset;
    /** The node that has the character `i`, and where in it. */
    const point = (i) => {
      const n = nodes.findLast((n) => n.start <= i);
      return [n.node, i - n.start];
    };
    const seen = new Map();
    for (const match of text.matchAll(words)) {
      const word = match[0], start = match.index, end = start + word.length;
      if (start > place) break;
      if (end >= place) {
        const range = document.createRange();
        const [last, offset] = point(end - 1);
        range.setStart(...point(start));
        range.setEnd(last, offset + 1);
        // (Beside a text, the caret is at its nearest word. A few pixels
        // are between two lines.)
        const hit = Array.from(range.getClientRects()).some((r) =>
          x >= r.left - 1 && x <= r.right + 1 && y >= r.top - 4 && y <= r.bottom + 4);
        if (hit) return { word, before: seen.get(word) || 0 };
      }
      seen.set(word, (seen.get(word) || 0) + 1);
    }
    return null;
  };

  /** What the app is told about a double-click at (x, y) on `target`; null for nothing. */
  const clicked = (target, x, y) => {
    if (!(target instanceof Element) || target.closest(notWords)) return null;
    const page = document.getElementById("kiri-page");
    if (!page.contains(target)) return null;
    const block = target.closest("[data-line]");
    if (block?.matches("p, h1, h2, h3, h4, h5, h6, .table, .code")) {
      const found = wordAt(block, x, y);
      return found && { line: Number(block.dataset.line), word: found.word, before: found.before };
    }
    if (!wordAt(target, x, y)) return null;
    // Front matter, or HTML of the file, which has no line of its own: the
    // start of the block that it is in or after.
    const before = blocks().findLast((el) => el.contains(target)
      || el.compareDocumentPosition(target) & Node.DOCUMENT_POSITION_FOLLOWING);
    return { line: Number(before?.dataset.line) || 1, word: "", before: 0 };
  };

  document.addEventListener("dblclick", (e) => {
    if (!e.isTrusted || e.button !== 0 || e.metaKey || e.ctrlKey || e.altKey || e.shiftKey) return;
    const found = clicked(e.target, e.clientX, e.clientY);
    if (found) post({ clicked: found });
  });

  const waiting = () => document.querySelector("figure.mermaid") !== null && !(window.mermaid && window.DOMPurify);

  // MARK: Pictures and media from elsewhere

  // What the path of a file in the document's folder starts with (null
  // for a document that has no folder yet).
  let folder = null;

  /**
   * How many of the page's pictures and media come from the web (`remote`)
   * and from files outside the document's folder (`outside`). The app
   * shows its notice by this; what holds them back is the page's Content
   * Security Policy and the app, which serves the files.
   */
  const external = () => {
    let remote = 0, outside = 0;
    const count = (value) => {
      if (!value) return;
      let url;
      try { url = new URL(value, document.baseURI); } catch (e) { return; }
      if (url.protocol === "http:" || url.protocol === "https:") {
        remote++;
      } else if (url.protocol === "kiri-preview:" && url.host === "file") {
        let path = url.pathname;
        try { path = decodeURIComponent(path); } catch (e) { /* as it is */ }
        if (folder === null || !path.startsWith(folder)) outside++;
      }
    };
    const page = document.getElementById("kiri-page");
    const trees = [page, ...Array.from(page.querySelectorAll(".mail-html")).map((el) => el.shadowRoot).filter(Boolean)];
    for (const el of trees.flatMap((tree) => Array.from(tree.querySelectorAll("img, source, video, audio, track, input[type=image], embed, object")))) {
      count(el.getAttribute("src"));
      count(el.getAttribute("poster"));
      count(el.getAttribute("data"));
      for (const part of (el.getAttribute("srcset") || "").split(",")) count(part.trim().split(/\s+/)[0]);
    }
    return { remote, outside };
  };

  // What `external` can't see (a picture named in a style): the policy
  // says when it has held one back.
  let told = false;
  document.addEventListener("securitypolicyviolation", (e) => {
    const directive = e.effectiveDirective || e.violatedDirective || "";
    if (told || !/^(img|media)-src/.test(directive) || !/^https?:/i.test(e.blockedURI || "")) return;
    told = true;
    post({ blocked: "remote" });
  });

  /** A page style without its sizes. */
  const colorsOf = (css) => css.replace(/--(scale|page-width):[^;]*;/g, "");

  const state = () => Object.assign({ top: topLine(), waiting: waiting() }, external());

  window.kiriPreview = {
    /**
     * Shows a rendering: `html` (unchanged when null) in the page's colors
     * `style` (unchanged when null), at the block that has `line` (where
     * it is when null), its diagrams drawn if Mermaid has loaded. `inFolder`
     * comes with `html`: what the paths of files in the document's folder
     * start with (null without a folder). Returns the line of the block at
     * the top, whether diagrams wait for Mermaid (`redraw` once it has
     * loaded), and how many pictures and media come from the web and from
     * outside the folder.
     */
    async show(html, style, line, inFolder) {
      const page = document.getElementById("kiri-page");
      const keep = line === null ? topLine() : line;
      // Beside the text, the exact place, not only its block.
      const place = syncing && line === null ? placeNow() : null;
      const stay = () => { if (place) goTo(place); else scrollToLine(keep); };
      // Only the text size or the width changed (a pinch, many times a
      // second): the diagrams, drawn in the theme's colors and the page's font, stay as they are.
      const recolored = style !== null && colorsOf(style) !== colorsOf(document.getElementById("kiri-style").textContent);
      if (style !== null) document.getElementById("kiri-style").textContent = style;
      if (html !== null) {
        folder = inFolder === undefined ? null : inFolder;
        told = false;
        page.innerHTML = html;
        openMails(page);
        addCopyButtons(page);
        restoreTasks(page);
        prepareZoomables(page);
      }
      marks = null;
      stay();
      if (recolored && html === null) {
        // Another font: its lines break elsewhere once its faces are here.
        try { await document.fonts.ready; } catch (e) { /* as it is */ }
        marks = null;
        stay();
      }
      if (window.mermaid && document.querySelector("figure.mermaid") && (html !== null || recolored)) {
        await drawMermaid();
        prepareZoomables(page);
        marks = null;
        stay();
      }
      return state();
    },
    /** Draws the diagrams again (Mermaid has loaded), keeping the place. */
    async redraw(line) {
      const keep = line === null ? topLine() : line;
      const place = syncing && line === null ? placeNow() : null;
      await drawMermaid();
      prepareZoomables(document.getElementById("kiri-page"));
      marks = null;
      if (place) goTo(place); else scrollToLine(keep);
      return state();
    },
    /**
     * The text beside the page is scrolled to `line` (with how far into
     * it) of its `lines`, `rest` screens from its end: the page goes there,
     * and from now on tells where the reader scrolls it.
     */
    follow(line, rest, lines) {
      syncing = true;
      leads = false;
      if (lines !== lineCount) { lineCount = lines; marks = null; }
      followed = { line, rest };
      goTo(followed);
    },
    /** Before the page prints, and after it. */
    async startPrinting() {
      fitTables();
      await drawForPaper();
      return true;
    },
    endPrinting() {
      removePaperDrawings();
      for (const box of document.querySelectorAll(".table.tight")) box.classList.remove("tight");
    },
    /** Where the page is, for the self-test. */
    place: () => Object.assign(placeNow(), { y: window.scrollY, end: pageEnd() }),
    /**
     * A pinch's magnification, or a ⌘-scroll's (`amount`, 0.1 is 10%
     * larger), at (x, y) in the window; `began` for a gesture's first.
     * The figure under it zooms: `{figure: true}`; anywhere else nothing
     * changes here (the app changes the text size).
     */
    zoomAt,
    /** View ▸ Bigger Text (1), Smaller Text (-1) and Actual Size (0) for an SVG file's picture. */
    zoomPicture(step) {
      const figure = document.querySelector("figure.svg-view.zoomable");
      if (figure) stepZoom(figure, step);
      return figure ? zoomOf(figure).s : null;
    },
    /** A figure's zoom (the `n`th zoomable one), for the self-test. */
    zoomState(n) {
      const figure = document.querySelectorAll(".zoomable")[n];
      return figure ? zoomOf(figure) : null;
    },
    topLine,
    /** What a double-click there would tell, for the self-test. */
    clicked: (x, y) => clicked(document.elementFromPoint(x, y), x, y),
  };
})();
