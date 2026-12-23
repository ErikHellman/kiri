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
        let scale = UserDefaults.standard.object(forKey: Prefs.textScaleKey) as? Double ?? 1
        scroll.scale(to: scale)
    }

    /// A link opens in the browser or in Mail. One to a file does nothing:
    /// the file came from anywhere.
    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        let url = link as? URL ?? (link as? String).flatMap(URL.init(string:))
        if let url, ["http", "https", "mailto"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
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
