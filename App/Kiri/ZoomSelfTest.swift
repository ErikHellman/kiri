#if DEBUG || KIRI_SELFTEST
import AppKit
import KiriKit
import WebKit

/// The checks of pinch and ⌘-scroll zoom (`ZoomGestures`): a ⌘-scroll is
/// made as the system makes one, with the wheel and ⌘, and handed to the
/// app's monitor (`ZoomGestures.handle`), never posted to the system.
extension SelfTest {
    /// A ⌘-scroll of `lines` notches of a wheel (positive: pushed away, up)
    /// at `point` in `window` (its coordinates).
    static func commandScroll(at point: NSPoint, in window: NSWindow, lines: Int32) -> NSEvent? {
        // (A mouse event made for the window, turned into a scroll: so the
        // event knows its window and where in it, as one from the system does.)
        guard let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: .command, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
                                             pressure: 0),
              let event = moved.cgEvent?.copy() else { return nil }
        event.type = .scrollWheel
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: Int64(lines))
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 0)
        event.flags = .maskCommand
        return NSEvent(cgEvent: event)
    }

    /// A ⌘-scroll on a trackpad: `points` of precise scrolling (positive:
    /// fingers pushed away) in `phase` (1 began, 2 changed, 4 ended), or
    /// going on by itself after the fingers lift in `momentum` (1 began,
    /// 2 going on, 3 ended), at `point` in `window`.
    static func trackpadScroll(_ points: Int64, phase: Int64, momentum: Int64 = 0, at point: NSPoint, in window: NSWindow) -> NSEvent? {
        guard let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: .command, timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
                                             pressure: 0),
              let event = moved.cgEvent?.copy() else { return nil }
        event.type = .scrollWheel
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: 1)
        event.setIntegerValueField(.scrollWheelEventPointDeltaAxis1, value: points)
        event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: points.signum())
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        event.flags = .maskCommand
        return NSEvent(cgEvent: event)
    }

    /// A trackpad ⌘-scroll of `events` × `points`, through the app's event
    /// queue; what it scrolled in all (the events' own deltas).
    static func postTrackpadScroll(_ points: Int64, events count: Int, at point: NSPoint, in window: NSWindow) async -> Double {
        var events = [trackpadScroll(0, phase: 1, at: point, in: window)]
        for _ in 0..<count { events.append(trackpadScroll(points, phase: 2, at: point, in: window)) }
        events.append(trackpadScroll(0, phase: 4, at: point, in: window))
        for event in events.compactMap({ $0 }) { NSApp.postEvent(event, atStart: false) }
        await settle(200)
        return events.compactMap { $0 }.reduce(0) { $0 + Double($1.scrollingDeltaY) }
    }

    /// A pinch's event (`magnification` added, `phase` 1 began, 2 changed,
    /// 4 ended) at `point` in `window`, as the trackpad sends one.
    static func pinch(_ magnification: Double, phase: Int64, at point: NSPoint, in window: NSWindow) -> NSEvent? {
        guard let moved = NSEvent.mouseEvent(with: .mouseMoved, location: point, modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 0,
                                             pressure: 0),
              let event = moved.cgEvent?.copy(), let gesture = CGEventType(rawValue: 29),
              let kind = CGEventField(rawValue: 110), let amount = CGEventField(rawValue: 113),
              let stage = CGEventField(rawValue: 132) else { return nil }
        // (A gesture event of the magnify kind; the fields are the system's.)
        event.type = gesture
        event.setIntegerValueField(kind, value: 8)
        event.setDoubleValueField(amount, value: magnification)
        event.setIntegerValueField(stage, value: phase)
        return NSEvent(cgEvent: event)
    }

    /// A whole pinch of `steps` events of `each` at `point`, through the
    /// app's event queue as the trackpad's come (the monitor, then the view).
    static func postPinch(_ each: Double, steps: Int, at point: NSPoint, in window: NSWindow) async {
        var events = [pinch(0, phase: 1, at: point, in: window)]
        for _ in 0..<steps { events.append(pinch(each, phase: 2, at: point, in: window)) }
        events.append(pinch(0, phase: 4, at: point, in: window))
        for event in events.compactMap({ $0 }) { NSApp.postEvent(event, atStart: false) }
        await settle(150)
    }

    /// A ⌘-scroll at `point` in `window`, through the app's monitor; true
    /// when a zoom target took it.
    static func commandScrolled(at point: NSPoint, in window: NSWindow, lines: Int32) -> Bool {
        guard let event = commandScroll(at: point, in: window, lines: lines), event.window === window,
              ZoomGestures.isCommandScroll(event) else { return false }
        return ZoomGestures.handle(event)
    }

    /// The middle of `view`, in its window's coordinates.
    private static func middle(of view: NSView) -> NSPoint {
        view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
    }

    // MARK: Pictures

    /// A picture (in a window of its own): a ⌘-scroll zooms it in and out
    /// around the pointer, and a drag moves it once it is larger than
    /// the panel. It is at its actual size again afterwards.
    static func pictureZoomStage(_ image: ImageViewer) async {
        let canvas = image.canvasForTests
        guard let window = canvas.window, let scroll = canvas.enclosingScrollView else {
            report(false, "a picture in a window, for the ⌘-scroll checks"); return
        }
        let center = middle(of: scroll)
        // (Made as the system makes one: in the window, where it was given.)
        let made = commandScroll(at: center, in: window, lines: 1)
        report(made?.window === window && made.map { abs($0.locationInWindow.x - center.x) < 1 && abs($0.locationInWindow.y - center.y) < 1 } == true
               && made.map(ZoomGestures.isCommandScroll) == true,
               "a ⌘-scroll made for the test is in the window at the point given (\(made?.locationInWindow ?? .zero), \(center))")

        _ = image.zoom(.actualSize)
        let before = image.magnification
        let tookUp = commandScrolled(at: center, in: window, lines: 1)
        let up = image.magnification
        report(tookUp && abs(up - before * 1.1) < 0.001, "a ⌘-scroll pushed away (a wheel's notch up) zooms a picture in 10% (\(before) → \(up))")
        let tookDown = commandScrolled(at: center, in: window, lines: -1)
        report(tookDown && abs(image.magnification - before) < 0.01,
               "a ⌘-scroll pulled back zooms it out (\(up) → \(image.magnification))")

        // A pinch, through the event queue, as far as the fingers go.
        let unpinched = image.magnification
        await postPinch(0.04, steps: 5, at: center, in: window)
        let pinched = image.magnification
        report(abs(pinched - unpinched * pow(1.04, 5)) < 0.01,
               "a pinch out over a picture zooms it in as far as the fingers go (\(unpinched) → \(pinched))")
        _ = image.zoom(.actualSize)
        // A trackpad's ⌘-scroll: a little scrolling, a little zoom.
        let scrolled = await postTrackpadScroll(1, events: 3, at: center, in: window)
        let smooth = pow(1 + scrolled / 3 / 200, 3)
        report(scrolled > 0 && abs(image.magnification - smooth) < 0.005 && pow(smooth, 1.0 / 3) < 1.05,
               "a trackpad ⌘-scroll zooms a picture as far as it scrolls, under 5% an event (1.0 → \(image.magnification) for \(scrolled) points, expected \(smooth))")
        // Scrolling that goes on after the fingers lift doesn't zoom on.
        let lifted = image.magnification
        let coasting = [1, 2, 2, 3].compactMap { trackpadScroll(8, phase: 0, momentum: $0, at: center, in: window) }
        for event in coasting { NSApp.postEvent(event, atStart: false) }
        await settle(150)
        report(coasting.count == 4 && coasting.allSatisfy(ZoomGestures.isMomentum) && abs(image.magnification - lifted) < 0.0001,
               "a trackpad ⌘-scroll's momentum after the fingers lift doesn't zoom a picture on (\(lifted) → \(image.magnification))")
        _ = image.zoom(.actualSize)

        // Larger than the panel: around the pointer, and a drag moves it.
        for _ in 0..<30 where canvas.visibleRect.width >= canvas.bounds.width - 0.5 { _ = image.zoom(.bigger) }
        guard canvas.visibleRect.width < canvas.bounds.width - 0.5, canvas.visibleRect.height < canvas.bounds.height - 0.5 else {
            report(false, "a picture zoomed larger than its panel (\(image.magnification), \(canvas.visibleRect.size), \(canvas.bounds.size))")
            _ = image.zoom(.actualSize)
            return
        }
        let off = NSPoint(x: center.x + scroll.bounds.width / 4, y: center.y + scroll.bounds.height / 5)
        let under = canvas.convert(off, from: nil)
        let zoomedFrom = image.magnification
        _ = commandScrolled(at: off, in: window, lines: 1)
        let stillUnder = canvas.convert(off, from: nil)
        report(image.magnification > zoomedFrom * 1.09 && hypot(stillUnder.x - under.x, stillUnder.y - under.y) < 1.5,
               "a ⌘-scroll zooms around the pointer: what is under it stays (\(under) → \(stillUnder), \(zoomedFrom) → \(image.magnification))")

        let origin = canvas.visibleRect.origin
        let scale = canvas.convert(NSSize(width: 1, height: 1), to: nil).width
        if let drag = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged, mouseCursorPosition: .zero, mouseButton: .left) {
            // Right 40 points and down 30.
            drag.setIntegerValueField(.mouseEventDeltaX, value: 40)
            drag.setIntegerValueField(.mouseEventDeltaY, value: 30)
            if let event = NSEvent(cgEvent: drag) { canvas.mouseDragged(with: event) }
        }
        let moved = canvas.visibleRect.origin
        // (The picture's view is flipped: down is further down it.)
        let expected = NSPoint(x: origin.x - 40 / scale, y: origin.y - 30 / scale)
        report(abs(moved.x - expected.x) < 0.5 && abs(moved.y - expected.y) < 0.5,
               "a drag moves a zoomed picture with the pointer (\(origin) → \(moved), expected \(expected))")
        _ = image.zoom(.actualSize)
    }

    // MARK: Text

    /// Text in the editor: a ⌘-scroll changes the text size, 10% for a
    /// wheel's notch, up for bigger, and smoothly with a trackpad (a
    /// little scrolling, a little change); a pinch changes it as far as
    /// the fingers go. In this launch only: the saved preference stays.
    static func textZoomStage(_ view: NSView) async {
        guard let window = view.window else { report(false, "an editor in a window, for the ⌘-scroll checks"); return }
        let defaults = UserDefaults.standard
        let given = defaults.volatileDomain(forName: UserDefaults.argumentDomain)[Prefs.textScaleKey]
        let saved = defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[Prefs.textScaleKey] as? Double
        func scale() -> Double { defaults.object(forKey: Prefs.textScaleKey) as? Double ?? 1 }
        defer { setArgument(Prefs.textScaleKey, plist: given) }

        setArgument(Prefs.textScaleKey, plist: 1.0)
        let point = middle(of: view)
        let tookUp = commandScrolled(at: point, in: window, lines: 1)
        let up = scale()
        report(tookUp && abs(up - 1.1) < 0.001, "a wheel's ⌘-scroll pushed away over text makes the text 10% bigger (1.0 → \(up))")
        let tookDown = commandScrolled(at: point, in: window, lines: -1)
        report(tookDown && abs(scale() - 1) < 0.001, "pulled back, it makes it smaller again (\(up) → \(scale()))")

        // A trackpad: a little scrolling, a little change, through the event
        // queue as the trackpad's come. (From 150%, away from 100%, where
        // the end of a gesture settles.)
        setArgument(Prefs.textScaleKey, plist: 1.5)
        let scrolled = await postTrackpadScroll(1, events: 4, at: point, in: window)
        let expected = TextZoomScale.settled(1.5 * pow(2, scrolled / TextZoomScale.scrollToDouble))
        report(scrolled > 0 && scale() > 1.5 && abs(scale() - expected) < 0.011 && scrolled / 4 < 10,
               "a trackpad ⌘-scroll changes the text as far as it scrolls (1.5 → \(scale()) for \(scrolled) points, expected \(expected))")

        // A pinch, as the trackpad sends one, through the event queue.
        setArgument(Prefs.textScaleKey, plist: 1.5)
        await postPinch(0.02, steps: 5, at: point, in: window)
        let pinched = scale()
        report(abs(pinched - TextZoomScale.settled(1.5 * pow(1.02, 5))) < 0.011,
               "a pinch out over text makes the text bigger as far as the fingers go (1.5 → \(pinched))")
        // From the largest size the steps had, it still grows.
        setArgument(Prefs.textScaleKey, plist: 2.0)
        await postPinch(0.05, steps: 4, at: point, in: window)
        report(scale() > 2.05, "a pinch out from 200% goes on growing (2.0 → \(scale()))")
        _ = commandScrolled(at: point, in: window, lines: 1)
        report(defaults.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?[Prefs.textScaleKey] as? Double == saved,
               "zooming text in a test launch doesn't write the saved text size (\(saved.map { "\($0)" } ?? "not set"))")
    }

    // MARK: SVG

    /// An SVG file's picture, in its preview: ⌘+ and ⌘0 zoom it.
    static func svgZoomStage(_ tab: DocumentTab, _ preview: MarkdownPreview) async {
        let web = preview.webView
        guard let window = tab.window else { report(false, "an SVG in a window, for the zoom checks"); return }
        FrontEditor.shared.selfTestMain(window)
        func scale() async -> Double {
            await pageJSON(web, "const z = kiriPreview.zoomState(0); return { s: z ? z.s : -1 };")?["s"] as? Double ?? -2
        }
        var before = await scale()
        for _ in 0..<40 where before < 0 {
            await settle(50)
            before = await scale()
        }
        // In the middle of the page, between its room above and the
        // larger room below for the status bar.
        let placed = await pageJSON(web, """
            const r = document.querySelector('figure.svg-view > img, figure.svg-view > svg').getBoundingClientRect();
            const page = getComputedStyle(document.getElementById('kiri-page'));
            const middle = (innerHeight + parseFloat(page.paddingTop) - parseFloat(page.paddingBottom)) / 2;
            return { dx: r.left + r.width / 2 - innerWidth / 2, dy: r.top + r.height / 2 - middle, width: r.width };
            """) ?? [:]
        report(abs(placed["dx"] as? Double ?? 99) < 2 && abs(placed["dy"] as? Double ?? 99) < 2 && placed["width"] as? Double ?? 0 > 0,
               "an SVG's picture is in the middle of its preview (\(placed))")
        let zoomed = EditAction.zoomMedia(.bigger)
        var bigger = before
        for _ in 0..<20 where bigger == before {
            await settle(50)
            bigger = await scale()
        }
        report(before == 1 && zoomed && abs(bigger - 1.25) < 0.01, "⌘+ zooms an SVG's picture in its preview (\(before) → \(bigger))")
        _ = EditAction.zoomMedia(.actualSize)
        var reset = bigger
        for _ in 0..<20 where reset != 1 {
            await settle(50)
            reset = await scale()
        }
        report(reset == 1, "⌘0 puts an SVG's picture back (\(reset))")
    }

    // MARK: Videos

    /// A video: ⌘+ zooms its picture (the player's own magnification),
    /// ⌘0 fits it again, and a ⌘-scroll zooms it.
    static func videoZoomStage(_ video: VideoViewer, in window: NSWindow) async {
        FrontEditor.shared.selfTestMain(window)
        let before = video.magnificationForTests
        let zoomed = EditAction.zoomMedia(.bigger)
        await settle(100)
        let bigger = video.magnificationForTests
        report(zoomed && abs(before - 1) < 0.01 && bigger > 1.2, "⌘+ zooms a video's picture (\(before) → \(bigger))")
        _ = EditAction.zoomMedia(.actualSize)
        await settle(100)
        report(abs(video.magnificationForTests - 1) < 0.01, "⌘0 fits a video's picture again (\(video.magnificationForTests))")
        if let player = video.playerView {
            let took = commandScrolled(at: middle(of: player), in: window, lines: 1)
            await settle(100)
            report(took && video.magnificationForTests > 1.09, "a ⌘-scroll pushed away zooms a video in (\(video.magnificationForTests))")
            _ = EditAction.zoomMedia(.actualSize)
            await settle(100)
            // A pinch, through the event queue, to the player's zoom.
            let unpinched = video.magnificationForTests
            await postPinch(0.04, steps: 5, at: middle(of: player), in: window)
            let pinched = video.magnificationForTests
            report(abs(pinched - unpinched * pow(1.04, 5)) < 0.02,
                   "a pinch out over a video zooms its picture as far as the fingers go (\(unpinched) → \(pinched))")
            _ = EditAction.zoomMedia(.actualSize)
        }
    }

    // MARK: Diagrams

    /// The page as WebKit draws it, as a PNG at `path`.
    static func snapshot(_ web: WKWebView, to path: String) async {
        // (A zoomed diagram's buttons show, as under the pointer.)
        let shown = await pageJSON(web, """
            const all = [...document.querySelectorAll('.zoomable.zoomed > .zoom-controls')];
            all.forEach(c => { c.style.opacity = '1'; c.style.transition = 'none'; });
            // On the paper, as the window shows it (the page itself is clear).
            document.documentElement.style.background = 'var(--surface)';
            return { controls: all.length, opacity: all.map(c => getComputedStyle(c).opacity).join(' ') };
            """)
        print("SELFTEST info zoom controls shown for the snapshot: \(shown ?? [:])")
        await settle(200)
        let image: NSImage? = await withCheckedContinuation { done in
            web.takeSnapshot(with: nil) { image, _ in done.resume(returning: image) }
        }
        guard let tiff = image?.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        else { print("SELFTEST info no snapshot of the page"); return }
        try? png.write(to: URL(fileURLWithPath: path))
        print("SELFTEST info page snapshot at \(path)")
    }

    /// For a picture: the first diagram, in the middle of the page,
    /// zoomed to `percent`, with its + − and percent showing as they do
    /// under the pointer (which a launch in the background doesn't have).
    static func zoomDiagramForPicture(_ preview: MarkdownPreview, percent: Double) async {
        _ = await pageJSON(preview.webView, """
            const f = document.querySelectorAll('.zoomable')[0];
            if (!f) return {};
            f.scrollIntoView({ block: 'center' });
            const r = f.querySelector(':scope > svg').getBoundingClientRect();
            kiriPreview.zoomAt(r.left + r.width / 2, r.top + r.height / 2, \(percent / 100 - 1), true);
            f.querySelector(':scope > .zoom-controls').style.opacity = '1';
            return {};
            """)
        await settle(300)
    }

    /// Mermaid diagrams in a Markdown preview zoom by themselves: a pinch
    /// or a ⌘-scroll over one (`kiriPreview.zoomAt`) zooms it and no
    /// other, the page's text size as it was, its + − and percent showing
    /// on it; over the text nothing zooms there (the app changes the text
    /// size); the keyboard zooms, moves and puts it back; a new rendering
    /// keeps a diagram's zoom; a double-click and the percent put it back.
    /// The preview shows the file's text as it was afterwards.
    static func diagramZoomStage(_ tab: DocumentTab, _ preview: MarkdownPreview) async {
        let web = preview.webView
        guard let window = web.window else { report(false, "a preview in a window, for the diagram zoom checks"); return }
        let fileText = tab.controller.textView?.string ?? tab.document.text
        let state = """
            const z = (n) => { const s = kiriPreview.zoomState(n); return s ? s.s : -1; };
            const figures = document.querySelectorAll('.zoomable');
            const controls = figures[0] ? figures[0].querySelector(':scope > .zoom-controls') : null;
            return { first: z(0), second: z(1), figures: figures.length,
                     zoomed: document.querySelectorAll('.zoomable.zoomed').length,
                     text: getComputedStyle(document.getElementById('kiri-page')).fontSize,
                     buttons: controls ? controls.querySelectorAll('button').length : 0,
                     percent: controls ? controls.querySelector('.zoom-reset').textContent : '' };
            """
        /// Scrolls the `n`th diagram to the middle of the page; where its
        /// middle is (the page's coordinates).
        func diagram(_ n: Int) async -> (x: Double, y: Double)? {
            let at = await pageJSON(web, """
                const f = document.querySelectorAll('.zoomable')[\(n)];
                if (!f) return {};
                f.scrollIntoView({ block: 'center' });
                const r = f.querySelector(':scope > svg').getBoundingClientRect();
                return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
                """)
            guard let x = at?["x"] as? Double, let y = at?["y"] as? Double else { return nil }
            return (x, y)
        }
        /// The page's (x, y) in the window.
        func inWindow(_ x: Double, _ y: Double) -> NSPoint {
            web.convert(NSPoint(x: x, y: web.isFlipped ? y : web.bounds.height - y), to: nil)
        }

        let start = await pageJSON(web, state) ?? [:]
        guard start["figures"] as? Int == 2, let first = await diagram(0) else {
            report(false, "two diagrams that zoom, for the zoom checks (\(start))"); return
        }
        report(start["first"] as? Double == 1 && start["buttons"] as? Int == 3,
               "a drawn diagram has + − and percent buttons and is at its size (\(start))")

        // A pinch over the first: it zooms, the second and the text don't.
        let pinched = await pageJSON(web, "return kiriPreview.zoomAt(\(first.x), \(first.y), 0.5, true);") ?? [:]
        let afterPinch = await pageJSON(web, state) ?? [:]
        report(pinched["figure"] as? Bool == true && afterPinch["first"] as? Double ?? 0 > 1.4 && afterPinch["second"] as? Double == 1
               && afterPinch["text"] as? String == start["text"] as? String && afterPinch["percent"] as? String == "150%"
               && afterPinch["zoomed"] as? Int == 1,
               "a pinch over a diagram zooms that diagram only, the page's text as it was (\(pinched), \(afterPinch))")

        // The same through the app: a ⌘-scroll over the second diagram.
        if let second = await diagram(1) {
            let scaleBefore = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
            let took = commandScrolled(at: inWindow(second.x, second.y), in: window, lines: 1)
            var after: [String: Any] = [:]
            for _ in 0..<20 {
                await settle(50)
                after = await pageJSON(web, state) ?? [:]
                if after["second"] as? Double ?? 1 != 1 { break }
            }
            report(took && abs((after["second"] as? Double ?? 0) - 1.1) < 0.01
                   && UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1 == scaleBefore,
                   "a ⌘-scroll pushed away over a diagram zooms it, not the text (\(after))")
            // A trackpad's: a little scrolling, a little zoom.
            let from = after["second"] as? Double ?? 0
            let scrolled = await postTrackpadScroll(1, events: 3, at: inWindow(second.x, second.y), in: window)
            let expected = from * pow(1 + scrolled / 3 / 200, 3)
            var smooth: Double = from
            for _ in 0..<20 where smooth == from {
                await settle(50)
                smooth = await pageJSON(web, state)?["second"] as? Double ?? 0
            }
            for _ in 0..<20 where abs(smooth - expected) > 0.001 {
                await settle(50)
                smooth = await pageJSON(web, state)?["second"] as? Double ?? 0
            }
            report(scrolled > 0 && abs(smooth - expected) < 0.005 && pow(expected / from, 1.0 / 3) < 1.05,
                   "a trackpad ⌘-scroll over a diagram zooms it as far as it scrolls, under 5% an event (\(from) → \(smooth) for \(scrolled) points, expected \(expected))")
        } else {
            report(false, "the second diagram, for the ⌘-scroll check")
        }

        // A pinch through the app, as the trackpad sends one: over a
        // diagram it zooms that diagram, over the text the text size.
        if let first = await diagram(0) {
            let from = await pageJSON(web, state)?["first"] as? Double ?? 0
            await postPinch(0.04, steps: 5, at: inWindow(first.x, first.y), in: window)
            var to = from
            for _ in 0..<40 where abs(to - from * pow(1.04, 5)) > 0.01 {
                await settle(50)
                to = await pageJSON(web, state)?["first"] as? Double ?? 0
            }
            report(abs(to - from * pow(1.04, 5)) < 0.01,
                   "a pinch out over a diagram (through the app) zooms it as far as the fingers go (\(from) → \(to))")
        }
        let paragraph = "[...document.querySelectorAll('#kiri-page p')].find(p => p.textContent.startsWith('Text between'))"
        let size = "return { size: parseFloat(getComputedStyle(\(paragraph)).fontSize) };"
        let prose = await pageJSON(web, """
            const p = \(paragraph);
            if (!p) return {};
            p.scrollIntoView({ block: 'center' });
            const r = p.getBoundingClientRect();
            return { x: r.left + 4, y: r.top + r.height / 2 };
            """) ?? [:]
        if let x = prose["x"] as? Double, let y = prose["y"] as? Double {
            SelfTest.setArgument(Prefs.textScaleKey, plist: 1.0)
            await settle(300)
            let base = await pageJSON(web, size)?["size"] as? Double ?? 0
            await postPinch(0.04, steps: 5, at: inWindow(x, y), in: window)
            var grown = base
            for _ in 0..<40 where grown <= base * 1.1 {
                await settle(50)
                grown = await pageJSON(web, size)?["size"] as? Double ?? 0
            }
            let scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 0
            report(base > 0 && abs(scale - TextZoomScale.settled(pow(1.04, 5))) < 0.011 && grown > base * 1.1,
                   "a pinch out over the preview's text (through the app) makes the text bigger (\(base) → \(grown) pt, text size \(scale))")
            SelfTest.setArgument(Prefs.textScaleKey, plist: 1.0)
            await settle(300)
        } else {
            report(false, "the preview's text, for the pinch check (\(prose))")
        }

        // Over the text: not a diagram's.
        let beforeText = await pageJSON(web, state) ?? [:]
        let text = await pageJSON(web, """
            const p = [...document.querySelectorAll('#kiri-page p')].find(p => p.textContent.startsWith('Text between'));
            if (!p) return {};
            p.scrollIntoView({ block: 'center' });
            const r = p.getBoundingClientRect();
            return kiriPreview.zoomAt(r.left + 4, r.top + r.height / 2, 0.5, true);
            """) ?? [:]
        let afterText = await pageJSON(web, state) ?? [:]
        report(text["figure"] as? Bool == false && afterText["first"] as? Double == beforeText["first"] as? Double,
               "a pinch over the text is not a diagram's (\(text))")

        // The keyboard, on the first diagram.
        let keys = await pageJSON(web, """
            const f = document.querySelectorAll('.zoomable')[0];
            f.scrollIntoView({ block: 'center' });
            f.focus();
            const key = (k) => f.dispatchEvent(new KeyboardEvent('keydown', { key: k, bubbles: true, cancelable: true }));
            const at = () => kiriPreview.zoomState(0);
            key('0'); const zero = at().s;
            key('+'); const plus = at().s;
            const x = at().x; key('ArrowLeft'); const moved = at().x !== x;
            key('-'); const minus = at().s;
            return { zero, plus, moved, minus };
            """) ?? [:]
        report(keys["zero"] as? Double == 1 && keys["plus"] as? Double == 1.25 && keys["moved"] as? Bool == true
               && keys["minus"] as? Double == 1,
               "with the keyboard on a diagram, 0 puts it back, + zooms, an arrow moves it and − zooms out (\(keys))")

        // A new rendering keeps a diagram's zoom.
        _ = await pageJSON(web, "const f = document.querySelectorAll('.zoomable')[0]; const r = f.getBoundingClientRect(); "
                           + "return kiriPreview.zoomAt(r.left + r.width / 2, r.top + r.height / 2, 1, true);")
        let zoomedTo = await pageJSON(web, state)?["first"] as? Double ?? 0
        preview.show(text: fileText + "\n\nOne more line.\n", file: tab.document.location, line: nil)
        var kept: [String: Any] = [:]
        for _ in 0..<60 {
            await settle(100)
            kept = await pageJSON(web, "const more = document.body.textContent.includes('One more line.'); "
                                  + "const drawn = document.querySelectorAll('figure.mermaid.drawn > svg').length; "
                                  + "return Object.assign({ more, drawn }, (() => { \(state) })());") ?? [:]
            if kept["more"] as? Bool == true, kept["drawn"] as? Int == 2 { break }
        }
        report(zoomedTo > 1.9 && kept["more"] as? Bool == true && kept["first"] as? Double == zoomedTo && kept["zoomed"] as? Int == 2,
               "a new rendering keeps each diagram's zoom (\(zoomedTo), \(kept))")

        // A double-click puts the first back, the percent the second.
        let back = await pageJSON(web, """
            const both = document.querySelectorAll('.zoomable');
            both[0].querySelector(':scope > svg').dispatchEvent(new MouseEvent('dblclick', { bubbles: true, cancelable: true }));
            both[1].querySelector(':scope > .zoom-controls .zoom-reset').click();
            \(state)
            """) ?? [:]
        report(back["first"] as? Double == 1 && back["second"] as? Double == 1 && back["zoomed"] as? Int == 0 && back["percent"] as? String == "100%",
               "a double-click on a diagram and its percent button put them back (\(back))")

        // The file's text again, its diagrams drawn.
        preview.show(text: fileText, file: tab.document.location, line: nil)
        for _ in 0..<60 {
            await settle(100)
            let shown = await pageJSON(web, "return { more: document.body.textContent.includes('One more line.'), "
                                       + "drawn: document.querySelectorAll('figure.mermaid.drawn > svg').length };")
            if shown?["more"] as? Bool == false, shown?["drawn"] as? Int == 2 { break }
        }
        await settle(300)
    }
}
#endif
