import AppKit
import KiriKit

/// A note's text, beside the note: a small card with the look of the git
/// blame card (`BlameCardFrame`), that text is typed in. Above the text is
/// who wrote it, when the file says, and below it the answers others gave.
/// It is a view of the panel, not a window: it stays in it, and goes along
/// with the tab.
final class NoteCard: NSView {
    struct Content {
        var author: String?
        var text: String
        var replies: [PDFDetails.Reply]
        var editable: Bool
        /// Why it can't be changed.
        var reason: String?
    }

    static let formatted = "This text has formatting that Kiri can’t keep, so it can’t be changed here."
    static let formattedBox = "This text box has a look that Kiri can’t keep, so its text can’t be changed here."

    let text: PageTextView
    var onText: ((String) -> Void)?
    /// It is higher, or lower.
    var onSize: (() -> Void)?

    private let scroll = NSScrollView()
    private var author: NSTextField?
    private var replies: NSScrollView?
    private var reason: NSTextField?
    private var room = CGSize(width: width, height: 400)
    private var observer: NSObjectProtocol?

    static let width: CGFloat = 280
    private static let padding: CGFloat = 14
    private static let gap: CGFloat = 8
    private static let leastText: CGFloat = 40
    private static let mostText: CGFloat = 220
    private static let mostReplies: CGFloat = 140

    init(_ content: Content) {
        text = PageTextView(width: Self.width - 2 * Self.padding)
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: 100))
        wantsLayer = true
        layer?.cornerRadius = Honey.Radius.card.value
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        layer?.shadowOpacity = 0.18
        layer?.shadowRadius = 10
        layer?.shadowOffset = CGSize(width: 0, height: -4)

        text.string = content.text
        text.font = .honeyNunito(size: 15)
        text.textColor = .honey(Honey.fg)
        text.insertionPointColor = .honey(Honey.caret)
        text.isEditable = content.editable
        text.placeholder = !content.editable ? nil : NSAttributedString(string: "Write a note", attributes: [
            .font: NSFont.honeyNunito(size: 15), .foregroundColor: NSColor.honey(Honey.fgMuted)])
        text.setAccessibilityLabel("Note")
        text.setAccessibilityHelp(content.editable ? "Escape closes it" : content.reason ?? "Can’t be changed. Escape closes it")
        text.onText = { [weak self] in
            self?.onText?($0)
            self?.resize()
        }
        Self.put(text, in: scroll)
        addSubview(scroll)

        if let name = content.author, !name.isEmpty { author = label(name, .honeyNunito(size: 13, weight: .bold), Honey.fg) }
        author?.lineBreakMode = .byTruncatingTail
        author?.maximumNumberOfLines = 1
        if !content.replies.isEmpty { replies = answers(content.replies) }
        if let why = content.reason { reason = label(why, .honeyNunito(size: 13), Honey.fgMuted) }

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(content.author.map { "Note by \($0)" } ?? "Note")
        // (A view of AppKit's is drawn again for light and dark by itself,
        // and for another theme when it is told.)
        observer = NotificationCenter.default.addObserver(forName: .honeyThemeDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.needsDisplay = true
                self?.text.needsDisplay = true
            }
        }
        resize()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("not made from a nib") }

    isolated deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    private static func put(_ text: NSTextView, in scroll: NSScrollView) {
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.borderType = .noBorder
        scroll.documentView = text
    }

    private func label(_ string: String, _ font: NSFont, _ color: Honey.Token) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: string)
        label.font = font
        label.textColor = .honey(color)
        addSubview(label)
        return label
    }

    private func answers(_ list: [PDFDetails.Reply]) -> NSScrollView {
        let words = NSMutableAttributedString()
        for reply in list {
            if words.length > 0 { words.append(NSAttributedString(string: "\n\n")) }
            if !reply.author.isEmpty {
                words.append(NSAttributedString(string: reply.author + "\n", attributes: [
                    .font: NSFont.honeyNunito(size: 13, weight: .bold), .foregroundColor: NSColor.honey(Honey.fg)]))
            }
            words.append(NSAttributedString(string: reply.text, attributes: [
                .font: NSFont.honeyNunito(size: 13), .foregroundColor: NSColor.honey(Honey.fgMuted)]))
        }
        // (Measured with a layout manager, as `text` is.)
        let text = NSTextView(usingTextLayoutManager: false)
        text.frame = NSRect(x: 0, y: 0, width: Self.width - 2 * Self.padding, height: 20)
        text.isEditable = false
        text.drawsBackground = false
        text.textContainerInset = .zero
        text.textContainer?.lineFragmentPadding = 0
        text.textStorage?.setAttributedString(words)
        text.setAccessibilityLabel(list.count == 1 ? "1 reply" : "\(list.count) replies")
        let scroll = NSScrollView()
        Self.put(text, in: scroll)
        addSubview(scroll)
        return scroll
    }

    override var isFlipped: Bool { true }
    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.honey(Honey.surface).cgColor
        layer?.borderColor = NSColor.honey(Honey.line).cgColor
        layer?.shadowColor = .black
    }

    // MARK: Size

    /// The most it may take of the panel.
    func limit(to size: CGSize) {
        guard size != room else { return }
        room = size
        layoutCard()
    }

    private func resize() {
        if layoutCard() { onSize?() }
    }

    private static func height(of text: NSTextView?) -> CGFloat {
        guard let text, let manager = text.layoutManager, let container = text.textContainer else { return 0 }
        manager.ensureLayout(for: container)
        return max(manager.usedRect(for: container).height, manager.extraLineFragmentRect.maxY).rounded(.up)
    }

    /// Puts its parts one under the other; true when its size changed.
    @discardableResult
    private func layoutCard() -> Bool {
        let width = min(Self.width, max(120, room.width)), inner = width - 2 * Self.padding
        func fitting(_ label: NSTextField?) -> CGFloat {
            label.map { $0.sizeThatFits(NSSize(width: inner, height: .greatestFiniteMagnitude)).height.rounded(.up) } ?? 0
        }
        text.setFrameSize(NSSize(width: inner, height: text.frame.height))
        let top = fitting(author), bottom = fitting(reason)
        let answers = replies?.documentView as? NSTextView
        answers?.setFrameSize(NSSize(width: inner, height: answers?.frame.height ?? 0))
        let below = min(Self.mostReplies, Self.height(of: answers))
        let around = 2 * Self.padding + [top, bottom, below].reduce(0) { $0 + ($1 > 0 ? $1 + Self.gap : 0) }
        let most = max(Self.leastText / 2, min(Self.mostText, room.height - around))
        let least = text.isEditable ? min(Self.leastText, most) : 0
        let words = min(most, max(least, Self.height(of: text)))

        var y = Self.padding
        func place(_ view: NSView?, _ height: CGFloat) {
            guard let view, height > 0 else { return }
            view.frame = NSRect(x: Self.padding, y: y, width: inner, height: height)
            y += height + Self.gap
        }
        place(author, top)
        place(scroll, words)
        place(replies, below)
        place(reason, bottom)
        let size = NSSize(width: width, height: y - Self.gap + Self.padding)
        guard size != frame.size else { return false }
        setFrameSize(size)
        layer?.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: Honey.Radius.card.value,
                                   cornerHeight: Honey.Radius.card.value, transform: nil)
        return true
    }

    // MARK: Coming in

    /// A quick fade: text can be typed from the first moment. None with
    /// Motion off.
    func fadeIn() {
        let level = UserDefaults.standard.string(forKey: Prefs.motionKey).flatMap(HoneyMotionLevel.init(rawValue:)) ?? .system
        guard level != .off else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = Honey.quick
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(fade, forKey: "fade")
    }

    // The card's own ground is no way to the page under it.
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(text) }
    override func rightMouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

extension NSFont {
    /// Nunito at `size` of Honey's scale (docs/DESIGN.md §4), for AppKit's
    /// own text.
    static func honeyNunito(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        let descriptor = NSFontDescriptor(fontAttributes: [.family: "Nunito"])
            .addingAttributes([.traits: [NSFontDescriptor.TraitKey.weight: weight.rawValue]])
        return NSFont(descriptor: descriptor, size: size * Honey.textScale) ?? .systemFont(ofSize: size * Honey.textScale, weight: weight)
    }
}
