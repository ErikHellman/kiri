#if DEBUG
import AppKit
import KiriKit

/// The pictures of the help articles (`docs/help/images`), for
/// `scripts/help/shots.sh`. One launch makes one picture: the script opens a
/// made-up file and sets the state with the flags of the self-tests, and
/// this waits until the window is drawn, takes its picture and quits.
///
/// - `-KiriHelpShots <folder>`: writes `<article>.png` there.
/// - `-KiriHelpShot <article>`: the article.
/// - `-KiriHelpShotWait <seconds>`: how long the state needs (3 without it).
/// - `-KiriHelpShotSize <width>x<height>`: the document window (720x460).
/// - `-KiriHelpShotCut "<x> <y> <width> <height>"`: the part to keep, in
///   points from the top left. A negative y counts from the bottom.
/// - `-KiriHelpShotLog <path>`: the log that some of the articles open.
///
/// With `-KiriShowHelp <article>`, the picture is of the help window.
///
/// The window server gives the picture, as for the feedback window
/// (`WindowShot`). Thus the window stays in the background, and nothing else
/// on the screen is in the picture.
enum HelpShots {
    static let isOn = UserDefaults.standard.string(forKey: "KiriHelpShots") != nil

    private static let defaults = UserDefaults.standard
    private static let article = defaults.string(forKey: "KiriHelpShot") ?? "shot"
    /// Narrower pictures get a margin up to this width, so that text has the
    /// same size in all of them.
    private static let width: CGFloat = 720
    /// The question of a large file, while it is in the picture.
    private static var question: NSWindow?

    /// Called before the app opens anything.
    static func start() {
        guard isOn, let folder = defaults.string(forKey: "KiriHelpShots") else { return }
        looksActive()
        asksNothing()
        Task { @MainActor in
            let made = await make(in: URL(fileURLWithPath: folder))
            print("HELPSHOT \(made ? "made" : "FAIL") \(article)")
            fflush(stdout)
            SelfTest.quit()
        }
    }

    /// Windows draw as the front app's do: the switches and the window
    /// buttons have their colors, and web pages are drawn although another
    /// window covers them. The app itself stays in the background.
    private static func looksActive() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        for name in ["hasKeyAppearance", "hasMainAppearance", "_hasActiveAppearance", "_hasActiveControls"] {
            guard let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString(name)) else { continue }
            method_setImplementation(method, imp_implementationWithBlock(yes))
        }
        let visible: @convention(block) (AnyObject) -> UInt = { _ in NSWindow.OcclusionState.visible.rawValue }
        if let method = class_getInstanceMethod(NSWindow.self, NSSelectorFromString("occlusionState")) {
            method_setImplementation(method, imp_implementationWithBlock(visible))
        }
    }

    /// An alert would come up in front of the windows of all apps, so none
    /// does: each says what it would have asked, and is cancelled.
    private static func asksNothing() {
        LargeFileAnswer.forTests = .readOnly
        guard let method = class_getInstanceMethod(NSAlert.self, #selector(NSAlert.runModal)) else { return }
        let cancelled: @convention(block) (NSAlert) -> Int = { alert in
            print("HELPSHOT info \(article): no alert “\(alert.messageText)”")
            return NSApplication.ModalResponse.cancel.rawValue
        }
        method_setImplementation(method, imp_implementationWithBlock(cancelled))
    }

    private static func make(in folder: URL) async -> Bool {
        guard await wait({ DocumentWindow.all.contains(where: \.isVisible) }) else { return failed("no window") }
        let sizes = numbers("KiriHelpShotSize", "x") ?? [width, 460]
        // (A folder opens in a second window, a little later.)
        let start = Date(), seconds = max(defaults.double(forKey: "KiriHelpShotWait"), 3)
        var prepared = false
        while Date().timeIntervalSince(start) < seconds {
            for window in DocumentWindow.all where window.frame.size != NSSize(width: sizes[0], height: sizes[1]) {
                window.setFrame(NSRect(x: 60, y: 120, width: sizes[0], height: sizes[1]), display: true)
            }
            if !prepared, Date().timeIntervalSince(start) > 1.2 {
                prepared = true
                await prepare()
            }
            await SelfTest.settle(100)
        }
        guard let window = shownWindow() else { return failed("no window to show") }
        print("HELPSHOT info \(article): window \(Int(window.frame.width))x\(Int(window.frame.height)), "
              + "sheet \(window.attachedSheet != nil), "
              + "children \(window.childWindows?.count ?? 0)")
        // Drawn: two pictures in a row are the same.
        var last: Data?, picture: CGImage?
        for _ in 0..<40 {
            picture = compose(window)
            let data = picture?.dataProvider?.data as Data?
            if data != nil, data == last { break }
            last = data
            await SelfTest.settle(250)
        }
        guard let picture, let png = NSBitmapImageRep(cgImage: picture).representation(using: .png, properties: [:]) else {
            return failed("the window server gives no picture at 2x")
        }
        return (try? png.write(to: folder.appendingPathComponent("\(article).png"))) != nil
    }

    /// States that no flag of the self-tests reaches.
    private static func prepare() async {
        guard let window = DocumentWindow.front ?? DocumentWindow.all.first, let tab = window.tabs.selectedTab else { return }
        switch article {
        case "ask-ai":
            // (No model has a part in the picture: the answer is given.)
            AISettings.shared.testStart(mode: .apple)
            AIAssistant.modelForTests = { request, _ in request.text.replacingOccurrences(of: "small app that counts", with: "small app. It counts") }
            let text = tab.container.textView
            text.setSelectedRange((text.string as NSString).range(of: "A small app that counts the bees in a garden."))
            tab.model.ai.open()
            tab.model.ai.instruction = "use shorter sentences"
            tab.model.ai.send()
            _ = await wait { tab.model.ai.phase == .review }
        case "save":
            let text = tab.container.textView, line = (text.string as NSString).range(of: "- [ ] Plan")
            guard line.location != NSNotFound else { return }
            text.insertText("- [ ] Buy jars\n", replacementRange: NSRange(location: line.location, length: 0))
            // The tab gets its dot when an event closes the undo group.
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                NSApp.postEvent(event, atStart: false)
            }
        case "select-more":
            let text = tab.container.textView
            text.setSelectedRange(NSRange(location: (text.string as NSString).range(of: "nectar *").location, length: 0))
            for _ in 0..<12 where !(text.string as NSString).substring(with: text.selectedRange()).hasPrefix("mutating") {
                tab.model.controller?.expandSelection()
            }
        case "git-sidebar":
            func session() -> FolderSession? { DocumentWindow.all.lazy.compactMap { FolderSessions.session(for: $0) }.first }
            guard await wait({ session()?.root.children.isEmpty == false }), let session = session() else { return }
            for name in ["Sources", "notes"] {
                if let node = session.node(at: session.root.url.appendingPathComponent(name)) { session.toggle(node) }
            }
        case "language":
            tab.model.palette.toggleLanguages()
            tab.model.palette.text = "py"
        case "large-files":
            // The question itself comes up in front of all windows, and the
            // window server gives no picture of an alert. Here its content is
            // in a plain window behind all others, and so in the picture.
            let alert = KiriDocument.largeFileQuestion(name: "observations.csv", size: 182_400_000, canEdit: true)
            alert.layout()
            guard let content = alert.window.contentView else { return }
            let size = content.frame.size
            let card = NSWindow(contentRect: NSRect(x: (window.frame.midX - size.width / 2).rounded(), y: (window.frame.midY - size.height / 2).rounded(),
                                                    width: size.width, height: size.height),
                                styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
            card.isReleasedWhenClosed = false
            card.titlebarAppearsTransparent = true
            card.titleVisibility = .hidden
            card.contentView = content
            card.orderBack(nil)
            question = card
        case "logs":
            guard let path = defaults.string(forKey: "KiriHelpShotLog") else { return }
            KiriDocument.largeFileThresholdForTests = 1 << 16
            NSDocumentController.shared.openDocument(withContentsOf: URL(fileURLWithPath: path), display: true) { _, _, _ in }
            _ = await wait { window.tabs.selectedTab?.largeViewer != nil }
            guard let log = window.tabs.selectedTab else { return }
            log.model.find.board = NSPasteboard.withUniqueName()
            log.model.find.show()
            log.model.find.query = "WARN"
            _ = await wait { !log.model.find.isSearching }
            log.model.find.onlyMatchingLines = true
        case "remote-open":
            tab.model.palette.toggleRemote()
        case "remote-login", "remote-logs":
            // (A smaller log than 50 MB, which follows all the same.)
            KiriDocument.largeFileThresholdForTests = 1 << 16
            guard let path = defaults.string(forKey: "KiriHelpShotLog"),
                  let place = RemoteLocation(host: article == "remote-login" ? "hive" : "garden", path: path) else { return }
            NSDocumentController.shared.openDocument(withContentsOf: place.url, display: true) { _, _, _ in }
        default: break
        }
    }

    /// The window of the state: Settings or feedback, else the folder's,
    /// else the document's.
    private static func shownWindow() -> NSWindow? {
        let visible = NSApp.windows.filter(\.isVisible)
        if defaults.bool(forKey: "KiriShowSettings") { return visible.first { $0.identifier?.rawValue == SettingsView.windowID } }
        if defaults.string(forKey: "KiriShowFeedback") != nil || defaults.string(forKey: "KiriShowHelp") != nil {
            return visible.first { !($0 is DocumentNSWindow) && $0.styleMask.contains(.titled) && $0.sheetParent == nil }
        }
        let windows = DocumentWindow.all.filter(\.isVisible)
        return windows.first { FolderSessions.session(for: $0) != nil } ?? DocumentWindow.front ?? windows.first
    }

    // MARK: The picture

    /// The window with its sheet and its cards (windows of their own), on
    /// the canvas color, cut to the part to keep. sRGB, 2 pixels for a point.
    private static func compose(_ window: NSWindow) -> CGImage? {
        let frame = window.frame
        var cut = CGRect(origin: .zero, size: frame.size)
        if let part = numbers("KiriHelpShotCut", " "), part.count == 4 {
            let top = part[1] < 0 ? frame.height + part[1] : part[1]
            cut = CGRect(x: part[0], y: top, width: part[2], height: part[3]).intersection(cut)
        }
        guard !cut.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        // A whole window gets air around it if it is narrower than the others.
        let margin = cut.width < width ? (width - cut.width) / 2 : 0
        let air = cut.width < width && cut.size == frame.size ? 20.0 : 0
        let size = CGSize(width: cut.width + 2 * margin, height: cut.height + 2 * air)
        guard let context = CGContext(data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.setFillColor(Honey.canvas.color)
        context.fill(CGRect(x: 0, y: 0, width: context.width, height: context.height))
        context.scaleBy(x: 2, y: 2)
        // From here on in screen points: the kept part's bottom left corner is at the margin.
        context.translateBy(x: margin - frame.minX - cut.minX, y: air - (frame.maxY - cut.maxY))
        var layers = [window] + (window.childWindows ?? []).filter(\.isVisible)
        if let sheet = window.attachedSheet { layers += [sheet] + (sheet.childWindows ?? []).filter(\.isVisible) }
        if let question { layers.append(question) }
        for layer in layers {
            guard let image = WindowShot.windowServerImage(of: layer) else { return nil }
            // (On a screen with one pixel for a point the text would be blurred.)
            guard abs(CGFloat(image.width) - layer.frame.width * 2) <= 2 else {
                print("HELPSHOT info \(article): \(image.width) pixels for \(layer.frame.width) points")
                return nil
            }
            // (The question has lost the shadow of an alert.)
            if layer === question { context.setShadow(offset: CGSize(width: 0, height: -16), blur: 60, color: CGColor(gray: 0, alpha: 0.35)) }
            context.draw(image, in: layer.frame)
        }
        return context.makeImage()
    }

    // MARK: Helpers

    private static func numbers(_ key: String, _ separator: Character) -> [CGFloat]? {
        defaults.string(forKey: key).map { $0.split(separator: separator).compactMap { Double($0).map { CGFloat($0) } } }
    }

    private static func failed(_ why: String) -> Bool {
        print("HELPSHOT info \(article): \(why)")
        return false
    }

    private static func wait(_ done: () -> Bool) async -> Bool {
        for _ in 0..<200 where !done() { await SelfTest.settle(50) }
        return done()
    }
}

private extension Honey.Token {
    /// The light color, whatever the Mac shows now.
    var color: CGColor {
        CGColor(srgbRed: CGFloat(light >> 16 & 0xFF) / 255, green: CGFloat(light >> 8 & 0xFF) / 255, blue: CGFloat(light & 0xFF) / 255, alpha: 1)
    }
}
#endif
