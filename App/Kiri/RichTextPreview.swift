import AppKit
import KiriKit

/// An RTF file as it reads, with its fonts, colors and tables, in the
/// editor's place or beside its text (`TextPreview`). It is read-only: the
/// text of the file is what the editor changes.
final class RichTextPreview: NSObject, TextPreview, NSTextViewDelegate {
    private let scroll = RichTextScrollView()
    let text = NSTextView(usingTextLayoutManager: true)
    private(set) var isReady = false
    /// No line of the file is a line of what shows, so the text stays where
    /// it was, and so does this.
    let topLine = 1
    let enteredLine = 1
    private var generation = 0
    private var shown: String?
    private var waiting: [() -> Void] = []
    private weak var tab: DocumentTab?

    var view: NSView { scroll }
    var keyView: NSView { text }

    init(tab: DocumentTab) {
        self.tab = tab
        super.init()
        text.isEditable = false
        text.isRichText = true
        text.drawsBackground = false
        // Black text is light on a dark paper, and so on for other colors.
        text.usesAdaptiveColorMappingForDarkAppearance = true
        text.textContainerInset = NSSize(width: 34, height: 28)
        text.isVerticallyResizable = true
        text.autoresizingMask = .width
        text.textContainer?.widthTracksTextView = true
        text.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        text.usesFindBar = false
        text.delegate = self
        text.setAccessibilityLabel("Preview")
        scroll.documentView = text
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.automaticallyAdjustsContentInsets = false
        scroll.allowsMagnification = false
        restyle()
    }

    func show(text source: String, file: URL?, line: Int?, ready: (() -> Void)?) {
        if let ready { waiting.append(ready) }
        // Clear of the status bar, which is over the editor's place only.
        scroll.contentInsets.bottom = tab?.previewsBeside == true ? 0 : 52
        restyle()
        generation += 1
        if source == shown { return finish() }
        let generation = generation
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = RichText(source)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.generation == generation else { return }
                    self.shown = source
                    self.text.textStorage?.setAttributedString(result.text ?? Self.message)
                    self.finish()
                }
            }
        }
    }

    /// The text on white paper, in its own colors, as wide as the paper.
    func printView(for info: NSPrintInfo) -> NSView {
        let view = RichTextPrintView(frame: NSRect(origin: .zero, size: info.room))
        view.minSize = .zero
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.isVerticallyResizable = true
        if let storage = text.textStorage { view.textStorage?.setAttributedString(storage) }
        view.sizeToFit()
        return view
    }

    private static var message: NSAttributedString {
        NSAttributedString(string: "This RTF is damaged, and can’t be shown. Its text is under Text.",
                           attributes: [.font: NSFont.honeyNunito(size: 14, weight: .semibold), .foregroundColor: NSColor.honey(Honey.fg)])
    }

    private func finish() {
        isReady = true
        let waiting = waiting
        self.waiting = []
        for ready in waiting { ready() }
    }

    /// The text size makes all of it larger.
    func restyle() {
        scale(to: UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1)
    }

    func scale(to scale: Double) { scroll.scale(to: scale) }

    /// A link opens as one in a PDF does: another app and any file are asked
    /// about first.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        if let url { DocumentLink.open(url, from: textView.window, asksForFiles: true) }
        return true
    }
}

/// The text of an RTF file, read off the main thread. (It isn't changed
/// after that, so it can go from one to the other.)
nonisolated private struct RichText: @unchecked Sendable {
    let text: NSAttributedString?

    init(_ source: String) {
        // RTF is ASCII; what isn't, in files that break the rule, is
        // mostly of Windows.
        let data = source.data(using: .windowsCP1252) ?? Data(source.utf8)
        text = NSAttributedString(rtf: data, documentAttributes: nil)
    }
}

/// Scales what it shows with the text size, and keeps the lines within it.
private final class RichTextScrollView: NSScrollView, ZoomTarget {
    private var scale: CGFloat = 1

    func scale(to new: CGFloat) {
        guard new != scale else { return }
        scale = new
        layOutText()
    }

    override func tile() {
        super.tile()
        layOutText()
    }

    private func layOutText() {
        let size = contentView.frame.size
        guard size.width > 0, let documentView else { return }
        let bounds = NSSize(width: size.width / scale, height: size.height / scale)
        if contentView.bounds.size != bounds { contentView.setBoundsSize(bounds) }
        if documentView.frame.width != bounds.width { documentView.setFrameSize(NSSize(width: bounds.width, height: documentView.frame.height)) }
    }

    func zoomGesture(_ event: NSEvent) -> Bool? {
        TextZoom.gesture(event)
        return true
    }
}

/// The text on paper: as wide as the paper that the print window has, and
/// again when the person takes another one or another scale.
private final class RichTextPrintView: NSTextView {
    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        if let info = NSPrintOperation.current?.printInfo {
            let width = floor(info.room.width / (info.scalingFactor > 0 ? info.scalingFactor : 1))
            if width != frame.width {
                setFrameSize(NSSize(width: width, height: frame.height))
                sizeToFit()
            }
        }
        return super.knowsPageRange(range)
    }
}
